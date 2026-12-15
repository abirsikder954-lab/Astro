//
//  FFXHID.m
//  3106 — FF External
//

#import "FFXHID.h"

#import <dlfcn.h>
#import <mach/mach_time.h>
#import <math.h>

#pragma mark - Private ABI

typedef struct __IOHIDEvent *FFXIOHIDEventRef;
typedef struct __IOHIDEventSystemClient *FFXIOHIDEventSystemClientRef;
typedef double FFXIOHIDFloat;

// IOHIDEvent.h — digitizer transducer types and event masks.
static const uint32_t kFFXTransducerTypeHand = 3;
static const uint32_t kFFXEventRange = 1u << 0;
static const uint32_t kFFXEventTouch = 1u << 1;

typedef FFXIOHIDEventSystemClientRef (*FFXClientCreateFn)(CFAllocatorRef);
typedef void (*FFXClientDispatchFn)(FFXIOHIDEventSystemClientRef, FFXIOHIDEventRef);
typedef FFXIOHIDEventRef (*FFXDigitizerEventFn)(CFAllocatorRef, uint64_t, uint32_t, uint32_t,
                                                uint32_t, uint32_t, uint32_t,
                                                FFXIOHIDFloat, FFXIOHIDFloat, FFXIOHIDFloat,
                                                FFXIOHIDFloat, FFXIOHIDFloat,
                                                unsigned char, unsigned char, uint32_t);
typedef FFXIOHIDEventRef (*FFXFingerEventFn)(CFAllocatorRef, uint64_t, uint32_t, uint32_t,
                                             uint32_t, FFXIOHIDFloat, FFXIOHIDFloat,
                                             FFXIOHIDFloat, FFXIOHIDFloat, FFXIOHIDFloat,
                                             unsigned char, unsigned char, uint32_t);
typedef void (*FFXAppendEventFn)(FFXIOHIDEventRef, FFXIOHIDEventRef);

@implementation FFXHID {
    FFXIOHIDEventSystemClientRef _client;
    FFXClientCreateFn _clientCreate;
    FFXClientDispatchFn _clientDispatch;
    FFXDigitizerEventFn _digitizerEvent;
    FFXFingerEventFn _fingerEvent;
    FFXAppendEventFn _appendEvent;

    BOOL _available;
    BOOL _touchDown;
    uint32_t _fingerIndex;
    CGPoint _lastPoint;
}

+ (instancetype)sharedHID
{
    static FFXHID *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [FFXHID new]; });
    return shared;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _fingerIndex = 1;
        [self resolveSymbols];
    }
    return self;
}

- (void)dealloc
{
    [self releaseTouch];
}

- (void)resolveSymbols
{
    // IOKit's HID event interface lives in the private IOKit framework
    // on iOS; on the Simulator it is absent and every pointer stays NULL.
    void *handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW);
    if (!handle) handle = RTLD_DEFAULT;

    _clientCreate   = (FFXClientCreateFn)dlsym(handle, "IOHIDEventSystemClientCreate");
    _clientDispatch = (FFXClientDispatchFn)dlsym(handle, "IOHIDEventSystemClientDispatchEvent");
    _digitizerEvent = (FFXDigitizerEventFn)dlsym(handle, "IOHIDEventCreateDigitizerEvent");
    _fingerEvent    = (FFXFingerEventFn)dlsym(handle, "IOHIDEventCreateDigitizerFingerEvent");
    _appendEvent    = (FFXAppendEventFn)dlsym(handle, "IOHIDEventAppendEvent");

    _available = (_clientCreate && _clientDispatch && _digitizerEvent && _fingerEvent && _appendEvent);

    if (_available) {
        _client = _clientCreate(kCFAllocatorDefault);
        if (!_client) _available = NO;
    }
}

- (BOOL)available { return _available; }

#pragma mark - Event construction

- (FFXIOHIDEventRef)createHandEvent
{
    if (!_available) return NULL;

    // The "hand" container carries the finger; the HID stack ignores a
    // bare finger event on some builds.
    return _digitizerEvent(kCFAllocatorDefault,
                           mach_absolute_time(),
                           kFFXTransducerTypeHand,
                           0, 0, 0, 0,
                           0, 0, 0, 0, 0,
                           0, 0, 0);
}

- (FFXIOHIDEventRef)createFingerEventAt:(CGPoint)point range:(BOOL)range touch:(BOOL)touch
{
    if (!_available) return NULL;

    uint32_t mask = kFFXEventTouch;
    if (range) mask |= kFFXEventRange;

    return _fingerEvent(kCFAllocatorDefault,
                        mach_absolute_time(),
                        _fingerIndex,
                        2,                       // identity
                        mask,
                        point.x,
                        point.y,
                        0.0,                     // z
                        touch ? 1.0 : 0.0,       // tip pressure
                        0.0,                     // twist
                        (unsigned char)(range ? 1 : 0),
                        (unsigned char)(touch ? 1 : 0),
                        0);                      // options
}

- (BOOL)dispatchAt:(CGPoint)point range:(BOOL)range touch:(BOOL)touch
{
    if (!_available) return NO;

    FFXIOHIDEventRef hand = [self createHandEvent];
    FFXIOHIDEventRef finger = [self createFingerEventAt:point range:range touch:touch];
    if (!hand || !finger) return NO;

    _appendEvent(hand, finger);
    _clientDispatch(_client, hand);

    CFRelease(hand);
    CFRelease(finger);
    return YES;
}

#pragma mark - Public

- (BOOL)touchDownAt:(CGPoint)point
{
    if (!_available) return NO;
    if (_touchDown) return [self touchMoveTo:point];

    if (![self dispatchAt:point range:YES touch:YES]) return NO;

    _touchDown = YES;
    _lastPoint = point;
    return YES;
}

- (BOOL)touchMoveTo:(CGPoint)point
{
    if (!_available || !_touchDown) return NO;

    // Skip sub-pixel moves: each dispatch costs a full HID round trip.
    if (fabs(point.x - _lastPoint.x) < 0.5 && fabs(point.y - _lastPoint.y) < 0.5) {
        return YES;
    }

    if (![self dispatchAt:point range:YES touch:YES]) return NO;

    _lastPoint = point;
    return YES;
}

- (BOOL)touchUp
{
    if (!_available || !_touchDown) return NO;

    BOOL ok = [self dispatchAt:_lastPoint range:NO touch:NO];
    _touchDown = NO;
    return ok;
}

- (BOOL)tapAt:(CGPoint)point
{
    if (![self touchDownAt:point]) return NO;
    return [self touchUp];
}

- (CGPoint)currentPoint { return _lastPoint; }

- (void)releaseTouch
{
    if (_touchDown) {
        [self touchUp];
        _touchDown = NO;
    }
}

@end
