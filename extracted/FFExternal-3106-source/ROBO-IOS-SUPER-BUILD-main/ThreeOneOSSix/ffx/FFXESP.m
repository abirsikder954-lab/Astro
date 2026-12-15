//
//  FFXESP.m
//  3106 — FF External
//

#import "FFXESP.h"

#import <math.h>

#pragma mark - Config

@implementation FFXESPConfig

- (instancetype)init
{
    if ((self = [super init])) {
        _enabled = YES;
        _drawBox = YES;
        _drawHealth = YES;
        _drawName = YES;
        _drawDistance = YES;
        _drawFOV = YES;
        _drawLocalPlayer = NO;
        _enemyColor = [UIColor colorWithRed:1.00 green:0.27 blue:0.31 alpha:1.0];
        _teamColor = [UIColor colorWithRed:0.35 green:0.85 blue:0.45 alpha:1.0];
        _localColor = [UIColor colorWithRed:0.40 green:0.75 blue:1.00 alpha:1.0];
        _lineWidth = 1.5;
        _entityHeight = 180.0;      // cm
        _opacity = 1.0;
    }
    return self;
}

@end

#pragma mark - Overlay view

@implementation FFXESPView

- (instancetype)initWithFrame:(CGRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;
        self.userInteractionEnabled = NO;
        self.contentMode = UIViewContentModeRedraw;
        _config = [FFXESPConfig new];
    }
    return self;
}

- (void)tick
{
    [self setNeedsDisplay];
}

#pragma mark Drawing

- (void)drawRect:(CGRect)rect
{
    if (!self.config.isEnabled || !self.world || !self.aimbot) return;

    CGSize size = self.bounds.size;
    if (size.width <= 0 || size.height <= 0) return;

    self.world.screenSize = size;
    CGContextRef context = UIGraphicsGetCurrentContext();
    if (!context) return;

    CGContextSetAllowsAntialiasing(context, YES);
    CGContextSetShouldAntialias(context, YES);
    CGContextSetAlpha(context, (CGFloat)MAX(MIN(self.config.opacity, 1.0), 0.05));

    FFXPlayer *local = self.world.localPlayer;

    for (FFXPlayer *player in self.world.players) {
        if (player.isLocal && !self.config.drawLocalPlayer) continue;
        if (!player.onScreen) continue;

        UIColor *color = self.config.enemyColor;
        if (player.isLocal) {
            color = self.config.localColor;
        } else if (local && player.team == local.team) {
            color = self.config.teamColor;
        }

        [self drawEntity:player color:color context:context];
    }

    if (self.config.drawFOV) {
        [self drawFOVWithContext:context];
    }
}

- (void)drawEntity:(FFXPlayer *)player color:(UIColor *)color context:(CGContextRef)context
{
    CGPoint feet = player.screenPoint;

    FFXVector3 headWorld = player.position;
    headWorld.y += (float)self.config.entityHeight;

    CGPoint head = CGPointZero;
    if (![self.world projectWorld:headWorld toScreen:&head depth:NULL]) return;

    CGFloat height = fabs(feet.y - head.y);
    if (height < 6.0 || height > 2000.0) return;

    CGFloat width = height * 0.45;
    CGRect box = CGRectMake(feet.x - width * 0.5, head.y, width, height);

    CGContextSetStrokeColorWithColor(context, color.CGColor);
    CGContextSetLineWidth(context, self.config.lineWidth);
    CGContextStrokeRect(context, box);

    // Corner accents — cheaper to read than a full box at distance.
    CGFloat corner = MIN(width, height) * 0.28;
    CGContextSetLineWidth(context, self.config.lineWidth * 1.8);
    CGContextBeginPath(context);
    // top-left
    CGContextMoveToPoint(context, CGRectGetMinX(box), CGRectGetMinY(box) + corner);
    CGContextAddLineToPoint(context, CGRectGetMinX(box), CGRectGetMinY(box));
    CGContextAddLineToPoint(context, CGRectGetMinX(box) + corner, CGRectGetMinY(box));
    // top-right
    CGContextMoveToPoint(context, CGRectGetMaxX(box) - corner, CGRectGetMinY(box));
    CGContextAddLineToPoint(context, CGRectGetMaxX(box), CGRectGetMinY(box));
    CGContextAddLineToPoint(context, CGRectGetMaxX(box), CGRectGetMinY(box) + corner);
    // bottom-right
    CGContextMoveToPoint(context, CGRectGetMaxX(box), CGRectGetMaxY(box) - corner);
    CGContextAddLineToPoint(context, CGRectGetMaxX(box), CGRectGetMaxY(box));
    CGContextAddLineToPoint(context, CGRectGetMaxX(box) - corner, CGRectGetMaxY(box));
    // bottom-left
    CGContextMoveToPoint(context, CGRectGetMinX(box) + corner, CGRectGetMaxY(box));
    CGContextAddLineToPoint(context, CGRectGetMinX(box), CGRectGetMaxY(box));
    CGContextAddLineToPoint(context, CGRectGetMinX(box), CGRectGetMaxY(box) - corner);
    CGContextStrokePath(context);

    if (self.config.drawHealth && player.maxHealth > 0.0f) {
        [self drawHealthBarForPlayer:player box:box context:context];
    }

    if (self.config.drawName || self.config.drawDistance) {
        [self drawLabelForPlayer:player box:box color:color];
    }
}

- (void)drawHealthBarForPlayer:(FFXPlayer *)player box:(CGRect)box context:(CGContextRef)context
{
    CGFloat barWidth = 2.5;
    CGFloat spacing = 4.0;
    CGFloat fraction = player.healthFraction;

    CGRect track = CGRectMake(CGRectGetMinX(box) - spacing - barWidth,
                              CGRectGetMinY(box),
                              barWidth,
                              box.size.height);

    CGContextSetFillColorWithColor(context, [UIColor colorWithWhite:0.0 alpha:0.45].CGColor);
    CGContextFillRect(context, track);

    // Health colour: green → yellow → red.
    UIColor *fill;
    if (fraction > 0.6) {
        fill = [UIColor colorWithRed:0.35 green:0.85 blue:0.45 alpha:1.0];
    } else if (fraction > 0.3) {
        fill = [UIColor colorWithRed:1.00 green:0.80 blue:0.25 alpha:1.0];
    } else {
        fill = [UIColor colorWithRed:1.00 green:0.27 blue:0.31 alpha:1.0];
    }
    CGContextSetFillColorWithColor(context, fill.CGColor);

    CGFloat filled = track.size.height * fraction;
    CGRect bar = CGRectMake(CGRectGetMinX(track),
                            CGRectGetMaxY(track) - filled,
                            barWidth,
                            filled);
    CGContextFillRect(context, bar);
}

- (void)drawLabelForPlayer:(FFXPlayer *)player box:(CGRect)box color:(UIColor *)color
{
    UIFont *font = [UIFont monospacedSystemFontOfSize:10.0 weight:UIFontWeightBold];
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.alignment = NSTextAlignmentCenter;

    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    if (self.config.drawName) {
        [lines addObject:player.name.length ? player.name : @"ENEMY"];
    }
    if (self.config.drawDistance) {
        [lines addObject:[NSString stringWithFormat:@"%.0fm", player.distance]];
    }

    CGFloat y = CGRectGetMinY(box) - 14.0 * (CGFloat)lines.count - 2.0;

    for (NSUInteger i = 0; i < lines.count; i++) {
        NSDictionary *attributes = @{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: color,
            NSParagraphStyleAttributeName: style,
        };
        NSString *text = lines[i];
        CGSize textSize = [text sizeWithAttributes:attributes];
        CGRect rect = CGRectMake(CGRectGetMidX(box) - textSize.width * 0.5,
                                 y + 14.0 * (CGFloat)i,
                                 textSize.width,
                                 textSize.height);
        [text drawInRect:rect withAttributes:attributes];
    }
}

- (void)drawFOVWithContext:(CGContextRef)context
{
    CGFloat radius = self.aimbot.config.fovRadius;
    if (radius <= 0.0f) return;

    CGPoint center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));

    CGContextSetStrokeColorWithColor(context, [UIColor colorWithWhite:1.0 alpha:0.35].CGColor);
    CGContextSetLineWidth(context, 1.0);
    CGContextStrokeEllipseInRect(context,
                                 CGRectMake(center.x - radius, center.y - radius,
                                            radius * 2.0, radius * 2.0));

    // Crosshair.
    CGFloat tick = 6.0;
    CGContextBeginPath(context);
    CGContextMoveToPoint(context, center.x - tick, center.y);
    CGContextAddLineToPoint(context, center.x + tick, center.y);
    CGContextMoveToPoint(context, center.x, center.y - tick);
    CGContextAddLineToPoint(context, center.x, center.y + tick);
    CGContextStrokePath(context);
}

@end

#pragma mark - Overlay window

@interface FFXOverlayWindow ()
@property (nonatomic, strong, readwrite) FFXESPView *espView;
@end

@implementation FFXOverlayWindow

static FFXOverlayWindow *kFFXSharedWindow;

+ (instancetype)present
{
    if (kFFXSharedWindow) return kFFXSharedWindow;

    UIWindowScene *scene = [self activeWindowScene];
    FFXOverlayWindow *window = scene
        ? [[FFXOverlayWindow alloc] initWithWindowScene:scene]
        : [[FFXOverlayWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];

    window.windowLevel = UIWindowLevelAlert + 100.0;
    window.backgroundColor = UIColor.clearColor;
    window.opaque = NO;
    window.userInteractionEnabled = NO;
    window.hidden = NO;

    FFXESPView *view = [[FFXESPView alloc] initWithFrame:window.bounds];
    view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [window addSubview:view];
    window.espView = view;

    kFFXSharedWindow = window;
    return window;
}

+ (nullable instancetype)presentedWindow
{
    return kFFXSharedWindow;
}

+ (void)dismiss
{
    if (!kFFXSharedWindow) return;
    [kFFXSharedWindow.espView removeFromSuperview];
    kFFXSharedWindow.hidden = YES;
    kFFXSharedWindow = nil;
}

+ (nullable UIWindowScene *)activeWindowScene
{
    UIWindowScene *fallback = nil;

    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        if (scene.activationState == UISceneActivationStateForegroundActive) {
            return (UIWindowScene *)scene;
        }
        if (!fallback) fallback = (UIWindowScene *)scene;
    }

    return fallback;
}

@end
