//
//  FFXScanner.h
//  3106 — FF External
//
//  Structural discovery.
//
//  Free Fire is an il2cpp title, so every managed object begins with a
//  `Il2CppClass *klass` pointer that is *identical for every instance of a
//  class*. That gives a version-independent signature for the entity
//  array: a run of two or more pointers whose targets all share one klass
//  word. Everything else (which field is health, which is the view matrix)
//  is then inferred from the values themselves.
//
//  This is deliberately not offset-table driven: a table would break on
//  every game update, which is exactly what we are trying to avoid.
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "FFXTask.h"

NS_ASSUME_NONNULL_BEGIN

#pragma mark - Result types

/// The entity array plus the field layout inferred for it.
@interface FFXEntityLayout : NSObject
/// Address of the first element of the `Player *[]` array.
@property (nonatomic, assign) uint64_t itemsAddress;
/// Number of valid entries found.
@property (nonatomic, assign) NSUInteger count;
/// Addresses of the objects (kept in array order).
@property (nonatomic, copy) NSArray<NSNumber *> *objects;
/// Shared il2cpp klass word — a cheap identity check on the next refresh.
@property (nonatomic, assign) uint64_t klass;

@property (nonatomic, assign) uint32_t positionOffset;
@property (nonatomic, assign) uint32_t healthOffset;
@property (nonatomic, assign) uint32_t maxHealthOffset;
@property (nonatomic, assign) uint32_t teamOffset;
@property (nonatomic, assign) uint32_t nameOffset;
@property (nonatomic, assign) uint32_t deadOffset;

/// 0…1 confidence, used to pick between competing candidates.
@property (nonatomic, assign) double confidence;
@end

@interface FFXViewMatrix : NSObject
@property (nonatomic, assign) uint64_t address;
@property (nonatomic, assign) float matrix[16];
@property (nonatomic, assign) double confidence;
@end

#pragma mark - Scanner

@interface FFXScanner : NSObject

- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithTask:(FFXTask *)task NS_DESIGNATED_INITIALIZER;

/// Finds the `List<Player>` backing array. `hint` is the profile-pinned
/// items address, or 0 to scan. Returns nil when nothing validates.
- (nullable FFXEntityLayout *)findEntityLayoutWithHint:(uint64_t)hint;

/// Finds a world→clip matrix that projects the supplied world positions
/// onto a plausible screen. `positions` should be the entity positions
/// already resolved by `findEntityLayoutWithHint:`.
- (nullable FFXViewMatrix *)findViewMatrixProjectingPositions:(NSArray<NSValue *> *)positions;

/// Reads a Vector3 out of an object, guarded against NaNs and absurd
/// magnitudes. Returns NO when the value is not usable.
+ (BOOL)readPosition:(FFXVector3 *)out fromTask:(FFXTask *)task address:(uint64_t)address;

@end

NS_ASSUME_NONNULL_END
