//
//  FFXAimbot.h
//  3106 — FF External
//
//  Target selection and aim assist.
//
//  Aim is applied by *dragging* — the HID layer dispatches a finger that
//  moves by a fraction of the screen-space delta each frame. That keeps
//  the motion inside what the game's own input pipeline produces, so it
//  looks like a fast player rather than a teleport.
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "FFXWorld.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, FFXAimTargetMode) {
    /// Smallest screen distance from the crosshair (default).
    FFXAimTargetModeCrosshair = 0,
    /// Closest in world space.
    FFXAimTargetModeDistance,
    /// Lowest health first.
    FFXAimTargetModeHealth,
};

#pragma mark - Config

@interface FFXAimbotConfig : NSObject <NSCopying>

@property (nonatomic, assign, getter=isEnabled) BOOL enabled;
/// Radius in points around the crosshair that a target must fall inside.
@property (nonatomic, assign) float fovRadius;
/// 1 = snap instantly, higher = slower. Clamped to 1…30.
@property (nonatomic, assign) float smoothing;
/// Ignore entities further than this (metres).
@property (nonatomic, assign) float maxDistance;
@property (nonatomic, assign) FFXAimTargetMode targetMode;
/// Fire when the crosshair is within `triggerRadius` points of the target.
@property (nonatomic, assign, getter=isTriggerbotEnabled) BOOL triggerbot;
@property (nonatomic, assign) float triggerRadius;
/// Add sub-pixel jitter so the drag is not perfectly linear.
@property (nonatomic, assign) BOOL humanize;

@end

#pragma mark - Aimbot

@interface FFXAimbot : NSObject

- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithWorld:(FFXWorld *)world NS_DESIGNATED_INITIALIZER;

@property (nonatomic, strong) FFXAimbotConfig *config;
@property (nonatomic, strong, readonly, nullable) FFXPlayer *target;
/// Entities that passed the filter on the last update.
@property (nonatomic, readonly) NSUInteger candidateCount;
/// Short status line for the HUD.
@property (nonatomic, copy, readonly) NSString *status;

/// Runs one tick. Call at display rate while attached.
- (void)update;

/// Releases any injected touch and clears the target.
- (void)reset;

@end

NS_ASSUME_NONNULL_END
