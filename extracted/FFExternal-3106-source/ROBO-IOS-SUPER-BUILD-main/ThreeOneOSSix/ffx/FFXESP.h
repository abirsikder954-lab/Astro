//
//  FFXESP.h
//  3106 — FF External
//
//  The overlay. Draws boxes / health / distance for every entity using
//  the same projection the game uses, so the markers stay glued to the
//  models while the camera moves.
//

#import <UIKit/UIKit.h>
#import "FFXWorld.h"
#import "FFXAimbot.h"

NS_ASSUME_NONNULL_BEGIN

#pragma mark - Config

@interface FFXESPConfig : NSObject

@property (nonatomic, assign, getter=isEnabled) BOOL enabled;
@property (nonatomic, assign) BOOL drawBox;
@property (nonatomic, assign) BOOL drawHealth;
@property (nonatomic, assign) BOOL drawName;
@property (nonatomic, assign) BOOL drawDistance;
@property (nonatomic, assign) BOOL drawFOV;
@property (nonatomic, assign) BOOL drawLocalPlayer;

@property (nonatomic, strong) UIColor *enemyColor;
@property (nonatomic, strong) UIColor *teamColor;
@property (nonatomic, strong) UIColor *localColor;

/// Box stroke thickness in points.
@property (nonatomic, assign) CGFloat lineWidth;
/// Entity height in centimetres, used to derive the box from one point.
@property (nonatomic, assign) CGFloat entityHeight;
/// Alpha of the whole overlay (0…1).
@property (nonatomic, assign) CGFloat opacity;

@end

#pragma mark - Overlay view

@interface FFXESPView : UIView

- (instancetype)initWithFrame:(CGRect)frame NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

@property (nonatomic, strong, nullable) FFXWorld *world;
@property (nonatomic, strong, nullable) FFXAimbot *aimbot;
@property (nonatomic, strong) FFXESPConfig *config;

/// Marks the view dirty. Called from the controller's display link.
- (void)tick;

@end

#pragma mark - Overlay window

/// A transparent, non-interactive window above everything else. One
/// instance is enough for the whole app; `present` is idempotent.
@interface FFXOverlayWindow : UIWindow

+ (instancetype)present;

/// The live overlay, or nil when it is not on screen. Unlike `present`
/// this never creates a window — the frame loop uses it so a dismissed
/// overlay is not resurrected every tick.
+ (nullable instancetype)presentedWindow;

+ (void)dismiss;

@property (nonatomic, strong, readonly) FFXESPView *espView;

@end

NS_ASSUME_NONNULL_END
