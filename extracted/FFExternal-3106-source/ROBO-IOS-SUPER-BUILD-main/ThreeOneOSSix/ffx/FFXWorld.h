//
//  FFXWorld.h
//  3106 — FF External
//
//  Snapshot of the match: every entity, the local player, and the
//  camera projection. `refresh` is cheap (a handful of reads per entity)
//  and safe to run at display rate.
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "FFXTask.h"
#import "FFXOffsets.h"
#import "FFXScanner.h"

NS_ASSUME_NONNULL_BEGIN

#pragma mark - Entity

@interface FFXPlayer : NSObject

@property (nonatomic, assign) uint64_t address;
@property (nonatomic, assign) FFXVector3 position;
@property (nonatomic, assign) float health;
@property (nonatomic, assign) float maxHealth;
@property (nonatomic, assign) int32_t team;
@property (nonatomic, assign, getter=isDead) BOOL dead;
@property (nonatomic, assign, getter=isLocal) BOOL local;
@property (nonatomic, copy, nullable) NSString *name;

/// Metres from the local player. 0 for the local player itself.
@property (nonatomic, assign) float distance;
/// Projected position in points; only meaningful when `onScreen`.
@property (nonatomic, assign) CGPoint screenPoint;
@property (nonatomic, assign) BOOL onScreen;

- (float)healthFraction;

@end

#pragma mark - World

@interface FFXWorld : NSObject

- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithTask:(FFXTask *)task
                     offsets:(FFXOffsets *)offsets NS_DESIGNATED_INITIALIZER;

@property (nonatomic, strong, readonly) FFXTask *task;
@property (nonatomic, strong) FFXOffsets *offsets;

@property (nonatomic, copy, readonly) NSArray<FFXPlayer *> *players;
@property (nonatomic, strong, readonly, nullable) FFXPlayer *localPlayer;

/// True once a view matrix has been located.
@property (nonatomic, readonly) BOOL hasViewMatrix;
/// World-space camera origin, derived from the view matrix.
@property (nonatomic, readonly) FFXVector3 cameraPosition;
/// Size of the surface the projection targets (points). Defaults to the
/// main screen bounds; the overlay sets it explicitly.
@property (nonatomic, assign) CGSize screenSize;

/// Address of the entity array, for diagnostics.
@property (nonatomic, readonly) uint64_t entityItemsAddress;
/// il2cpp klass shared by every entity, for the tamper check.
@property (nonatomic, readonly) uint64_t entityKlass;
/// Human-readable discovery result.
@property (nonatomic, copy, readonly) NSString *layoutSummary;

#pragma mark Lifecycle

/// Runs the structural scan. Blocking — call on a background queue.
- (BOOL)attachWithError:(NSError **)error;

/// Drops all resolved state.
- (void)detach;

/// Re-reads entities and projection. Returns NO when the list no longer
/// validates (match ended, or the game remapped memory).
- (BOOL)refresh;

#pragma mark Projection

/// Projects a world position. `depth` is the clip-space W (positive in
/// front of the camera).
- (BOOL)projectWorld:(FFXVector3)world
            toScreen:(CGPoint *)screen
               depth:(float *)depth;

/// Raw 16-float view matrix, column-major, as Unity stores it.
- (const float *)viewMatrixBytes;

@end

NS_ASSUME_NONNULL_END
