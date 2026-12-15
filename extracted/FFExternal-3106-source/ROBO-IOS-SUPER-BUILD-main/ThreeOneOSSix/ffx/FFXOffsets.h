//
//  FFXOffsets.h
//  3106 — FF External
//
//  Free Fire ships a new binary every few weeks, so every structural
//  offset lives in a profile instead of in code. A profile is a JSON
//  document the user can edit on-device; the defaults below are the
//  starting point and are deliberately conservative.
//

#import <Foundation/Foundation.h>

@class FFXTask;

NS_ASSUME_NONNULL_BEGIN

#pragma mark - Pointer chain

/// `module + offset`, then N pointer dereferences.
///
/// Example: `[[[UnityFramework + 0x1A2B3C0] + 0x18] + 0x30]`
/// is `module = "UnityFramework"`, `offsets = @[@0x1A2B3C0, @0x18, @0x30]`.
@interface FFXPointerChain : NSObject <NSCopying>

@property (nonatomic, copy, readonly) NSString *module;
/// Used instead of `module` when the chain is absolute.
@property (nonatomic, readonly) uint64_t baseAddress;
/// Module-relative base plus every dereference offset, in order.
@property (nonatomic, copy, readonly) NSArray<NSNumber *> *offsets;

+ (instancetype)chainWithModule:(NSString *)module offsets:(NSArray<NSNumber *> *)offsets;
+ (instancetype)chainWithAddress:(uint64_t)address offsets:(NSArray<NSNumber *> *)offsets;

/// Resolves against a live task. `moduleBase` is the load address of
/// `module` (ignored for absolute chains). Returns 0 when any hop lands on
/// unreadable memory.
- (uint64_t)resolveInTask:(FFXTask *)task moduleBase:(uint64_t)moduleBase;

- (NSDictionary<NSString *, id> *)dictionaryRepresentation;
+ (nullable instancetype)chainFromDictionary:(NSDictionary<NSString *, id> *)dictionary;

@end

#pragma mark - Profile

@interface FFXOffsets : NSObject

#pragma mark Process

/// Executable names to attach to, tried in order.
@property (nonatomic, copy) NSArray<NSString *> *processNames;
/// Module that hosts il2cpp, i.e. where the chains below are based.
@property (nonatomic, copy) NSString *unityModule;

#pragma mark Singletons

/// Resolves to the local `Player` instance.
@property (nonatomic, strong) FFXPointerChain *localPlayerChain;
/// Resolves to the `List<Player>` holding every live player.
@property (nonatomic, strong) FFXPointerChain *entityListChain;
/// Resolves to the main `Camera` transform (world → screen).
@property (nonatomic, strong) FFXPointerChain *cameraChain;

#pragma mark List layout (il2cpp System.Collections.Generic.List<T>)

@property (nonatomic, assign) uint32_t listItemsOffset;   // default 0x10
@property (nonatomic, assign) uint32_t listSizeOffset;    // default 0x18
@property (nonatomic, assign) uint32_t listCapacityOffset; // default 0x1C

#pragma mark Player layout

@property (nonatomic, assign) uint32_t playerNameOffset;
@property (nonatomic, assign) uint32_t playerTeamOffset;
@property (nonatomic, assign) uint32_t playerHealthOffset;
@property (nonatomic, assign) uint32_t playerMaxHealthOffset;
@property (nonatomic, assign) uint32_t playerPositionOffset;
@property (nonatomic, assign) uint32_t playerRotationOffset;
@property (nonatomic, assign) uint32_t playerIsDeadOffset;
@property (nonatomic, assign) uint32_t playerBonesOffset;
@property (nonatomic, assign) uint32_t boneStride;

#pragma mark Camera layout

@property (nonatomic, assign) uint32_t viewMatrixOffset;
@property (nonatomic, assign) uint32_t fovOffset;

#pragma mark Aimbot

/// Bone index used for aiming (0 = head in Free Fire's rig).
@property (nonatomic, assign) NSInteger aimBoneIndex;
/// Bone index used for the head marker.
@property (nonatomic, assign) NSInteger headBoneIndex;
/// Maximum distance (cm) at which ESP/aim consider an entity.
@property (nonatomic, assign) float maxDistance;

#pragma mark Lifecycle

+ (instancetype)defaultProfile;

+ (nullable instancetype)profileFromJSONData:(NSData *)data error:(NSError **)error;
+ (nullable instancetype)profileFromURL:(NSURL *)url error:(NSError **)error;

- (NSData *)JSONData;
- (BOOL)writeToURL:(NSURL *)url error:(NSError **)error;

/// Structural sanity check. Catches a profile where a chain is empty or a
/// field offset is unaligned — both of which would silently read garbage.
- (BOOL)validate:(NSError **)error;

/// Short human-readable summary for the UI.
- (NSString *)summary;

@end

NS_ASSUME_NONNULL_END
