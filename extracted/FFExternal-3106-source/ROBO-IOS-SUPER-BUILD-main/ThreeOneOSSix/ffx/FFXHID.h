//
//  FFXHID.h
//  3106 — FF External
//
//  Global touch injection.
//
//  The aimbot runs in a background process, so it cannot use UIKit's
//  touch APIs — those only deliver into the app that owns the window. The
//  HID event system is global: dispatching a digitizer finger event moves
//  the cursor in whichever app is frontmost, which is exactly what an
//  external aimbot needs.
//
//  Every symbol is resolved with `dlsym`, so a build where the private
//  interface is unavailable degrades to `available == NO` instead of
//  failing at launch.
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

@interface FFXHID : NSObject

+ (instancetype)sharedHID;

/// True when every private symbol resolved. When NO, the aimbot reports
/// "touch injection unavailable" instead of silently doing nothing.
@property (nonatomic, readonly) BOOL available;

/// Begins a drag at `point`. No-op when a touch is already down.
- (BOOL)touchDownAt:(CGPoint)point;

/// Moves the active drag. Returns NO when no touch is down.
- (BOOL)touchMoveTo:(CGPoint)point;

/// Ends the drag.
- (BOOL)touchUp;

/// Down → up in one run-loop turn. Used by the triggerbot.
- (BOOL)tapAt:(CGPoint)point;

/// Point of the active drag (the last dispatched position).
@property (nonatomic, readonly) CGPoint currentPoint;

/// Always ends any active touch. Safe to call from `dealloc` / teardown.
- (void)releaseTouch;

@end

NS_ASSUME_NONNULL_END
