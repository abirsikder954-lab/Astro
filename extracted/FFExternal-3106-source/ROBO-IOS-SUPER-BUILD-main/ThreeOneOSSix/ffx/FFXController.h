//
//  FFXController.h
//  3106 — FF External
//
//  Public facade. Owns the kernel bring-up, the attach lifecycle, and the
//  display link that drives ESP + aimbot. The SwiftUI layer only ever
//  talks to this class.
//

#import <Foundation/Foundation.h>
#import "FFXKernel.h"
#import "FFXWorld.h"
#import "FFXAimbot.h"
#import "FFXESP.h"
#import "FFXOffsets.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, FFXSessionState) {
    FFXSessionStateIdle = 0,
    FFXSessionStateBooting,
    FFXSessionStateScanning,
    FFXSessionStateAttached,
    FFXSessionStateFailed,
};

extern NSString *const FFXControllerStateDidChangeNotification;

@interface FFXController : NSObject

+ (instancetype)sharedController;

#pragma mark State

@property (nonatomic, readonly) FFXSessionState state;
@property (nonatomic, copy, readonly, nullable) NSString *statusMessage;
@property (nonatomic, readonly) BOOL kernelReady;
@property (nonatomic, readonly) BOOL isAttached;
@property (nonatomic, readonly) NSUInteger entityCount;
@property (nonatomic, readonly) NSUInteger targetCount;
@property (nonatomic, readonly) double frameRate;
@property (nonatomic, copy, readonly) NSString *layoutSummary;

#pragma mark Configuration

@property (nonatomic, strong, readonly) FFXAimbotConfig *aimConfig;
@property (nonatomic, strong, readonly) FFXESPConfig *espConfig;
@property (nonatomic, strong, readonly) FFXOffsets *offsets;

/// Persists aim/ESP config to NSUserDefaults. Called automatically when
/// the app resigns active; safe to call any time.
- (void)saveSettings;

#pragma mark Lifecycle

/// Boots the kernel chain and attaches to the game. **Blocking** — runs the
/// scan on an internal serial queue and posts a state notification on
/// completion. Calling it while attached re-attaches.
- (void)attach;

/// Detaches, releases any injected touch, and hides the overlay.
- (void)detach;

/// Re-runs the structural scan (after a match change / game update).
- (void)rescan;

#pragma mark Offsets

/// Replaces the active profile and persists it to Documents.
- (BOOL)applyOffsetsJSON:(NSData *)json error:(NSError **)error;

/// Reads the persisted profile, or the built-in default.
- (NSData *)currentOffsetsJSON;

#pragma mark Overlay

/// Shows/hides the ESP window. Overlay presence is independent of aiming.
- (void)setOverlayVisible:(BOOL)visible;

#pragma mark Log

@property (nonatomic, copy, readonly) NSArray<NSString *> *logLines;
- (void)clearLog;

@end

NS_ASSUME_NONNULL_END
