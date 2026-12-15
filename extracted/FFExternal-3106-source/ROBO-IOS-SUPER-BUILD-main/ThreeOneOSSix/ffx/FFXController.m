//
//  FFXController.m
//  3106 — FF External
//

#import "FFXController.h"
#import "FFXHID.h"
#import "FFXBackgroundKeeper.h"

#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>

NSString *const FFXControllerStateDidChangeNotification = @"FFXControllerStateDidChangeNotification";

static NSString *const kFFXAimEnabledKey   = @"ffx.aim.enabled";
static NSString *const kFFXAimFOVKey       = @"ffx.aim.fov";
static NSString *const kFFXAimSmoothKey    = @"ffx.aim.smoothing";
static NSString *const kFFXAimDistanceKey  = @"ffx.aim.max_distance";
static NSString *const kFFXAimTriggerKey   = @"ffx.aim.triggerbot";
static NSString *const kFFXAimHumanizeKey  = @"ffx.aim.humanize";
static NSString *const kFFXAimModeKey      = @"ffx.aim.mode";

static NSString *const kFFXESPEnabledKey   = @"ffx.esp.enabled";
static NSString *const kFFXESPBoxKey       = @"ffx.esp.box";
static NSString *const kFFXESPHealthKey    = @"ffx.esp.health";
static NSString *const kFFXESPNameKey      = @"ffx.esp.name";
static NSString *const kFFXESPDistanceKey  = @"ffx.esp.distance";
static NSString *const kFFXESPFOVKey       = @"ffx.esp.fov";

#pragma mark - Display link proxy

@interface FFXDisplayLinkProxy : NSObject
@property (nonatomic, weak) FFXController *controller;
@end

@implementation FFXDisplayLinkProxy
- (void)tick:(CADisplayLink *)link
{
    [self.controller performSelector:@selector(handleDisplayLink:) withObject:link];
}
@end

#pragma mark - Controller

@interface FFXController ()
@property (nonatomic, readwrite) FFXSessionState state;
@property (nonatomic, copy, readwrite, nullable) NSString *statusMessage;
@property (nonatomic, strong, readwrite) FFXOffsets *offsets;
@property (nonatomic, strong, readwrite) FFXAimbotConfig *aimConfig;
@property (nonatomic, strong, readwrite) FFXESPConfig *espConfig;
@property (nonatomic, strong, nullable) FFXTask *task;
@property (nonatomic, strong, nullable) FFXWorld *world;
@property (nonatomic, strong, nullable) FFXAimbot *aimbot;
@property (nonatomic, strong, nullable) CADisplayLink *displayLink;
@property (nonatomic, strong) FFXDisplayLinkProxy *displayLinkProxy;
@property (nonatomic, strong) NSMutableArray<NSString *> *mutableLog;
@property (nonatomic, readwrite) double frameRate;
@end

@implementation FFXController {
    dispatch_queue_t _workQueue;
    BOOL _attaching;
    CFTimeInterval _lastFrameTime;
    NSUInteger _frameCounter;
}

+ (instancetype)sharedController
{
    static FFXController *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [FFXController new]; });
    return shared;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _workQueue = dispatch_queue_create("com.qingtang.3106.ffx", DISPATCH_QUEUE_SERIAL);
        _state = FFXSessionStateIdle;
        _mutableLog = [NSMutableArray array];
        _offsets = [self loadOffsets];
        _aimConfig = [FFXAimbotConfig new];
        _espConfig = [FFXESPConfig new];
        _displayLinkProxy = [FFXDisplayLinkProxy new];
        _displayLinkProxy.controller = self;
        [self loadSettings];
        [self log:@"module ready"];
    }
    return self;
}

#pragma mark - State

- (void)setState:(FFXSessionState)state
{
    _state = state;
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:FFXControllerStateDidChangeNotification
                                                            object:self];
    });
}

- (BOOL)kernelReady { return FFXKernel.sharedKernel.isReady; }
- (BOOL)isAttached { return self.state == FFXSessionStateAttached && self.world != nil; }
- (NSUInteger)entityCount { return self.world.players.count; }
- (NSUInteger)targetCount { return self.aimbot.candidateCount; }
- (NSString *)layoutSummary { return self.world.layoutSummary ?: @"—"; }

- (NSArray<NSString *> *)logLines { return [self.mutableLog copy]; }

#pragma mark - Attach

- (void)attach
{
    if (_attaching) return;
    _attaching = YES;

    self.state = FFXSessionStateBooting;
    self.statusMessage = @"Booting kernel…";
    [self log:@"attach requested"];

    __weak FFXController *weakSelf = self;
    dispatch_async(_workQueue, ^{
        [weakSelf performAttach];
    });
}

- (void)performAttach
{
    FFXKernel *kernel = FFXKernel.sharedKernel;
    FFXKernelResult result = [kernel bringUp];

    if (result != FFXKernelResultOK) {
        [self finishWithError:[NSString stringWithFormat:@"Kernel unavailable — %@",
                               kernel.lastError ?: @"unknown error"]];
        return;
    }

    self.statusMessage = @"Locating Free Fire…";
    [self log:@"kernel ready, resolving process"];

    NSArray<NSNumber *> *pids = [kernel processIDsMatchingNames:self.offsets.processNames];
    if (pids.count == 0) {
        [self finishWithError:@"Free Fire is not running. Open the game first."];
        return;
    }

    NSError *error = nil;
    mach_port_t port = [kernel taskPortForPID:pids.firstObject.intValue error:&error];
    if (port == MACH_PORT_NULL) {
        [self finishWithError:[NSString stringWithFormat:@"Could not attach — %@",
                               error.localizedDescription ?: @"task port denied"]];
        return;
    }

    [self log:[NSString stringWithFormat:@"attached to pid %@", pids.firstObject]];

    FFXTask *task = [[FFXTask alloc] initWithTaskPort:port pid:pids.firstObject.intValue];

    self.state = FFXSessionStateScanning;
    self.statusMessage = @"Scanning memory…";

    FFXWorld *world = [[FFXWorld alloc] initWithTask:task offsets:self.offsets];

    // UIScreen is main-thread only; copy the bounds across before the
    // projection is resolved.
    __block CGSize screenSize = CGSizeMake(390.0, 844.0);
    dispatch_sync(dispatch_get_main_queue(), ^{
        screenSize = UIScreen.mainScreen.bounds.size;
    });
    world.screenSize = screenSize;

    NSError *scanError = nil;
    BOOL ok = [world attachWithError:&scanError];
    if (!ok) {
        [task invalidate];
        [self finishWithError:scanError.localizedDescription ?: @"Scan failed."];
        return;
    }

    FFXAimbot *aimbot = [[FFXAimbot alloc] initWithWorld:world];
    aimbot.config = self.aimConfig;

    dispatch_async(dispatch_get_main_queue(), ^{
        self.task = task;
        self.world = world;
        self.aimbot = aimbot;
        self.statusMessage = nil;
        self.state = FFXSessionStateAttached;
        [self log:[NSString stringWithFormat:@"attached · %@", world.layoutSummary]];
        if (![[FFXBackgroundKeeper sharedKeeper] start]) {
            [self log:@"background audio unavailable — aim stops when app resigns"];
        }
        [self startDisplayLink];
        [self setOverlayVisible:self.espConfig.isEnabled];
        _attaching = NO;
    });
}

- (void)finishWithError:(NSString *)message
{
    [self log:[NSString stringWithFormat:@"error: %@", message]];

    dispatch_async(dispatch_get_main_queue(), ^{
        [self stopDisplayLink];
        [[FFXBackgroundKeeper sharedKeeper] stop];
        [self.task invalidate];
        self.task = nil;
        self.world = nil;
        self.aimbot = nil;
        self.statusMessage = message;
        self.state = FFXSessionStateFailed;
        [FFXOverlayWindow dismiss];
        _attaching = NO;
    });
}

- (void)detach
{
    [self log:@"detach"];

    dispatch_async(dispatch_get_main_queue(), ^{
        [self stopDisplayLink];
        [[FFXHID sharedHID] releaseTouch];
        [[FFXBackgroundKeeper sharedKeeper] stop];
        [self.aimbot reset];
        [self.task invalidate];
        self.task = nil;
        self.world = nil;
        self.aimbot = nil;
        self.statusMessage = nil;
        self.state = FFXSessionStateIdle;
        [FFXOverlayWindow dismiss];
    });
}

- (void)rescan
{
    if (!self.isAttached) {
        [self attach];
        return;
    }
    [self detach];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self attach];
    });
}

#pragma mark - Frame loop

- (void)startDisplayLink
{
    if (self.displayLink) return;

    CADisplayLink *link = [CADisplayLink displayLinkWithTarget:self.displayLinkProxy
                                                      selector:@selector(tick:)];
    link.preferredFrameRateRange = CAFrameRateRangeMake(60.0, 120.0, 60.0);
    [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    self.displayLink = link;
}

- (void)stopDisplayLink
{
    [self.displayLink invalidate];
    self.displayLink = nil;
    self.frameRate = 0;
}

- (void)handleDisplayLink:(CADisplayLink *)link
{
    if (!self.world || !self.aimbot) return;

    // FPS readout, averaged over one second.
    if (_lastFrameTime > 0) {
        _frameCounter++;
        CFTimeInterval delta = link.timestamp - _lastFrameTime;
        if (delta >= 1.0) {
            self.frameRate = (double)_frameCounter / delta;
            _frameCounter = 0;
            _lastFrameTime = link.timestamp;
        }
    } else {
        _lastFrameTime = link.timestamp;
    }

    if (![self.world refresh]) {
        [self log:@"entity list lost — detaching"];
        [self detach];
        return;
    }

    [self.aimbot update];
    [[FFXOverlayWindow presentedWindow].espView tick];
}

#pragma mark - Overlay

- (void)setOverlayVisible:(BOOL)visible
{
    dispatch_async(dispatch_get_main_queue(), ^{
        if (visible) {
            FFXOverlayWindow *window = [FFXOverlayWindow present];
            window.espView.world = self.world;
            window.espView.aimbot = self.aimbot;
            window.espView.config = self.espConfig;
            window.espView.frame = window.bounds;
            [window.espView tick];
        } else {
            [FFXOverlayWindow dismiss];
        }
    });
}

#pragma mark - Offsets

- (NSURL *)offsetsURL
{
    NSURL *documents = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory
                                                            inDomains:NSUserDomainMask].firstObject;
    return [documents URLByAppendingPathComponent:@"FFXOffsets.json"];
}

- (FFXOffsets *)loadOffsets
{
    NSURL *url = [self offsetsURL];
    if ([[NSFileManager defaultManager] fileExistsAtPath:url.path]) {
        NSError *error = nil;
        FFXOffsets *profile = [FFXOffsets profileFromURL:url error:&error];
        if (profile) return profile;
    }
    return [FFXOffsets defaultProfile];
}

- (NSData *)currentOffsetsJSON
{
    return [self.offsets JSONData] ?: [NSData data];
}

- (BOOL)applyOffsetsJSON:(NSData *)json error:(NSError **)error
{
    FFXOffsets *profile = [FFXOffsets profileFromJSONData:json error:error];
    if (!profile) return NO;

    if (![profile writeToURL:self.offsetsURL error:error]) return NO;
    self.offsets = profile;

    [self log:@"offsets updated — rescan required"];
    return YES;
}

#pragma mark - Settings

- (void)loadSettings
{
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;

    if ([defaults objectForKey:kFFXAimEnabledKey]) {
        self.aimConfig.enabled = [defaults boolForKey:kFFXAimEnabledKey];
        self.aimConfig.fovRadius = [defaults floatForKey:kFFXAimFOVKey];
        self.aimConfig.smoothing = [defaults floatForKey:kFFXAimSmoothKey];
        self.aimConfig.maxDistance = [defaults floatForKey:kFFXAimDistanceKey];
        self.aimConfig.triggerbot = [defaults boolForKey:kFFXAimTriggerKey];
        self.aimConfig.humanize = [defaults boolForKey:kFFXAimHumanizeKey];
        self.aimConfig.targetMode = [defaults integerForKey:kFFXAimModeKey];
    }

    if ([defaults objectForKey:kFFXESPEnabledKey]) {
        self.espConfig.enabled = [defaults boolForKey:kFFXESPEnabledKey];
        self.espConfig.drawBox = [defaults boolForKey:kFFXESPBoxKey];
        self.espConfig.drawHealth = [defaults boolForKey:kFFXESPHealthKey];
        self.espConfig.drawName = [defaults boolForKey:kFFXESPNameKey];
        self.espConfig.drawDistance = [defaults boolForKey:kFFXESPDistanceKey];
        self.espConfig.drawFOV = [defaults boolForKey:kFFXESPFOVKey];
    }
}

- (void)saveSettings
{
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;

    [defaults setBool:self.aimConfig.isEnabled forKey:kFFXAimEnabledKey];
    [defaults setFloat:self.aimConfig.fovRadius forKey:kFFXAimFOVKey];
    [defaults setFloat:self.aimConfig.smoothing forKey:kFFXAimSmoothKey];
    [defaults setFloat:self.aimConfig.maxDistance forKey:kFFXAimDistanceKey];
    [defaults setBool:self.aimConfig.isTriggerbotEnabled forKey:kFFXAimTriggerKey];
    [defaults setBool:self.aimConfig.humanize forKey:kFFXAimHumanizeKey];
    [defaults setInteger:self.aimConfig.targetMode forKey:kFFXAimModeKey];

    [defaults setBool:self.espConfig.isEnabled forKey:kFFXESPEnabledKey];
    [defaults setBool:self.espConfig.drawBox forKey:kFFXESPBoxKey];
    [defaults setBool:self.espConfig.drawHealth forKey:kFFXESPHealthKey];
    [defaults setBool:self.espConfig.drawName forKey:kFFXESPNameKey];
    [defaults setBool:self.espConfig.drawDistance forKey:kFFXESPDistanceKey];
    [defaults setBool:self.espConfig.drawFOV forKey:kFFXESPFOVKey];
}

#pragma mark - Log

- (void)log:(NSString *)message
{
    if (message.length == 0) return;

    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.dateFormat = @"HH:mm:ss";

    NSString *line = [NSString stringWithFormat:@"[%@] %@",
                      [formatter stringFromDate:[NSDate date]], message];

    dispatch_async(dispatch_get_main_queue(), ^{
        [self.mutableLog addObject:line];
        if (self.mutableLog.count > 200) {
            [self.mutableLog removeObjectAtIndex:0];
        }
    });
}

- (void)clearLog
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.mutableLog removeAllObjects];
    });
}

@end
