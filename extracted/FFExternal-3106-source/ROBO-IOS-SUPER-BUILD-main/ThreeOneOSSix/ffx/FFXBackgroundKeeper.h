//
//  FFXBackgroundKeeper.h
//  3106 — FF External
//
//  Keeps the app running while Free Fire is in the foreground.
//
//  iOS suspends a normal app the moment it resigns active, which would
//  stop the memory loop and drop the aim assist. Declaring the `audio`
//  background mode and running a silent, mixed playback session keeps the
//  process alive (the same mechanism podcast apps use for background
//  playback). Audio is silent and mixes with the game, so the user hears
//  nothing.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface FFXBackgroundKeeper : NSObject

+ (instancetype)sharedKeeper;

/// Starts the silent session. Idempotent.
- (BOOL)start;

/// Stops playback and deactivates the session. Idempotent.
- (void)stop;

@property (nonatomic, readonly, getter=isRunning) BOOL running;

@end

NS_ASSUME_NONNULL_END
