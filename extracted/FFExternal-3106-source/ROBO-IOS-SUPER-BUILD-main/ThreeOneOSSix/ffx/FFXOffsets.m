//
//  FFXOffsets.m
//  3106 — FF External
//

#import "FFXOffsets.h"
#import "FFXTask.h"

static NSString *const kFFXOffsetsErrorDomain = @"FFXOffsets";

#pragma mark - Pointer chain

@interface FFXPointerChain ()
@property (nonatomic, copy, readwrite) NSString *module;
@property (nonatomic, readwrite) uint64_t baseAddress;
@property (nonatomic, copy, readwrite) NSArray<NSNumber *> *offsets;
@end

@implementation FFXPointerChain

+ (instancetype)chainWithModule:(NSString *)module offsets:(NSArray<NSNumber *> *)offsets
{
    FFXPointerChain *chain = [FFXPointerChain new];
    chain.module = module ?: @"";
    chain.baseAddress = 0;
    chain.offsets = offsets ?: @[];
    return chain;
}

+ (instancetype)chainWithAddress:(uint64_t)address offsets:(NSArray<NSNumber *> *)offsets
{
    FFXPointerChain *chain = [FFXPointerChain new];
    chain.module = @"";
    chain.baseAddress = address;
    chain.offsets = offsets ?: @[];
    return chain;
}

- (uint64_t)resolveInTask:(FFXTask *)task moduleBase:(uint64_t)moduleBase
{
    if (!task.isValid || self.offsets.count == 0) return 0;

    uint64_t base = self.module.length > 0 ? moduleBase : self.baseAddress;
    if (base == 0) return 0;

    uint64_t address = base;
    for (NSUInteger i = 0; i < self.offsets.count; i++) {
        address += self.offsets[i].unsignedLongLongValue;
        // Every hop but the last is a pointer; the final one is the
        // address of the field itself.
        if (i + 1 < self.offsets.count) {
            address = [task readU64:address];
            if (address < 0x1000 || address > 0x0000FFFFFFFFFFFFULL) return 0;
        }
    }

    return address;
}

- (NSDictionary<NSString *, id> *)dictionaryRepresentation
{
    return @{
        @"module": self.module ?: @"",
        @"base": @(self.baseAddress),
        @"offsets": self.offsets ?: @[],
    };
}

+ (nullable instancetype)chainFromDictionary:(NSDictionary<NSString *, id> *)dictionary
{
    if (![dictionary isKindOfClass:NSDictionary.class]) return nil;

    FFXPointerChain *chain = [FFXPointerChain new];
    id module = dictionary[@"module"];
    chain.module = [module isKindOfClass:NSString.class] ? module : @"";

    id base = dictionary[@"base"];
    chain.baseAddress = [base isKindOfClass:NSNumber.class] ? [base unsignedLongLongValue] : 0;

    id offsets = dictionary[@"offsets"];
    if ([offsets isKindOfClass:NSArray.class]) {
        NSMutableArray<NSNumber *> *parsed = [NSMutableArray array];
        for (id value in offsets) {
            if ([value isKindOfClass:NSNumber.class]) {
                [parsed addObject:@([value unsignedLongLongValue])];
            }
        }
        chain.offsets = parsed;
    } else {
        chain.offsets = @[];
    }

    return chain;
}

- (id)copyWithZone:(NSZone *)zone
{
    return [FFXPointerChain chainWithModule:self.module offsets:self.offsets];
}

- (NSString *)description
{
    NSMutableString *text = [NSMutableString stringWithString:self.module.length ? self.module : @"abs"];
    for (NSNumber *offset in self.offsets) {
        [text appendFormat:@"+%#llx", offset.unsignedLongLongValue];
    }
    return text;
}

@end

#pragma mark - Profile

@implementation FFXOffsets

+ (instancetype)defaultProfile
{
    FFXOffsets *profile = [FFXOffsets new];

    profile.processNames = @[ @"FreeFire", @"Free Fire", @"FreeFireMax", @"FreeFireMAX" ];
    profile.unityModule = @"UnityFramework";

    // Chains are intentionally empty: the structural scanner fills them in
    // on first attach. A profile from the user (or a future version) can
    // pin them, which skips the scan entirely.
    profile.localPlayerChain = [FFXPointerChain chainWithModule:@"UnityFramework" offsets:@[]];
    profile.entityListChain = [FFXPointerChain chainWithModule:@"UnityFramework" offsets:@[]];
    profile.cameraChain = [FFXPointerChain chainWithModule:@"UnityFramework" offsets:@[]];

    // il2cpp List<T>: object header (0x10) then _items / _size / _version.
    profile.listItemsOffset = 0x10;
    profile.listSizeOffset = 0x18;
    profile.listCapacityOffset = 0x1C;

    // Field offsets inside Player. Zero means "discover at runtime".
    profile.playerNameOffset = 0;
    profile.playerTeamOffset = 0;
    profile.playerHealthOffset = 0;
    profile.playerMaxHealthOffset = 0;
    profile.playerPositionOffset = 0;
    profile.playerRotationOffset = 0;
    profile.playerIsDeadOffset = 0;
    profile.playerBonesOffset = 0;
    profile.boneStride = 8;

    profile.viewMatrixOffset = 0;
    profile.fovOffset = 0;

    profile.aimBoneIndex = 0;
    profile.headBoneIndex = 0;
    profile.maxDistance = 40000.0f;      // 400 m in cm

    return profile;
}

#pragma mark JSON

+ (nullable instancetype)profileFromJSONData:(NSData *)data error:(NSError **)error
{
    if (data.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:kFFXOffsetsErrorDomain
                                         code:-1
                                     userInfo:@{NSLocalizedDescriptionKey: @"Profile is empty."}];
        }
        return nil;
    }

    NSError *jsonError = nil;
    id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
    if (![object isKindOfClass:NSDictionary.class]) {
        if (error) *error = jsonError ?: [NSError errorWithDomain:kFFXOffsetsErrorDomain
                                                             code:-2
                                                         userInfo:@{NSLocalizedDescriptionKey: @"Profile is not a JSON object."}];
        return nil;
    }

    NSDictionary *json = object;
    FFXOffsets *profile = [FFXOffsets defaultProfile];

    id processNames = json[@"process_names"];
    if ([processNames isKindOfClass:NSArray.class] && [processNames count] > 0) {
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (id name in processNames) {
            if ([name isKindOfClass:NSString.class] && [name length] > 0) [names addObject:name];
        }
        if (names.count) profile.processNames = names;
    }

    id unityModule = json[@"unity_module"];
    if ([unityModule isKindOfClass:NSString.class] && [unityModule length] > 0) {
        profile.unityModule = unityModule;
    }

    FFXPointerChain *(^chainFor)(NSString *) = ^FFXPointerChain *(NSString *key) {
        id value = json[key];
        return [FFXPointerChain chainFromDictionary:value];
    };

    FFXPointerChain *localChain = chainFor(@"local_player_chain");
    if (localChain) profile.localPlayerChain = localChain;

    FFXPointerChain *listChain = chainFor(@"entity_list_chain");
    if (listChain) profile.entityListChain = listChain;

    FFXPointerChain *cameraChain = chainFor(@"camera_chain");
    if (cameraChain) profile.cameraChain = cameraChain;

    NSDictionary *list = json[@"list"];
    if ([list isKindOfClass:NSDictionary.class]) {
        profile.listItemsOffset = [self uint32:list[@"items"] fallback:profile.listItemsOffset];
        profile.listSizeOffset = [self uint32:list[@"size"] fallback:profile.listSizeOffset];
        profile.listCapacityOffset = [self uint32:list[@"capacity"] fallback:profile.listCapacityOffset];
    }

    NSDictionary *player = json[@"player"];
    if ([player isKindOfClass:NSDictionary.class]) {
        profile.playerNameOffset = [self uint32:player[@"name"] fallback:profile.playerNameOffset];
        profile.playerTeamOffset = [self uint32:player[@"team"] fallback:profile.playerTeamOffset];
        profile.playerHealthOffset = [self uint32:player[@"health"] fallback:profile.playerHealthOffset];
        profile.playerMaxHealthOffset = [self uint32:player[@"max_health"] fallback:profile.playerMaxHealthOffset];
        profile.playerPositionOffset = [self uint32:player[@"position"] fallback:profile.playerPositionOffset];
        profile.playerRotationOffset = [self uint32:player[@"rotation"] fallback:profile.playerRotationOffset];
        profile.playerIsDeadOffset = [self uint32:player[@"is_dead"] fallback:profile.playerIsDeadOffset];
        profile.playerBonesOffset = [self uint32:player[@"bones"] fallback:profile.playerBonesOffset];
        profile.boneStride = [self uint32:player[@"bone_stride"] fallback:profile.boneStride];
    }

    NSDictionary *camera = json[@"camera"];
    if ([camera isKindOfClass:NSDictionary.class]) {
        profile.viewMatrixOffset = [self uint32:camera[@"view_matrix"] fallback:profile.viewMatrixOffset];
        profile.fovOffset = [self uint32:camera[@"fov"] fallback:profile.fovOffset];
    }

    NSDictionary *aim = json[@"aimbot"];
    if ([aim isKindOfClass:NSDictionary.class]) {
        id bone = aim[@"aim_bone"];
        if ([bone isKindOfClass:NSNumber.class]) profile.aimBoneIndex = [bone integerValue];
        id head = aim[@"head_bone"];
        if ([head isKindOfClass:NSNumber.class]) profile.headBoneIndex = [head integerValue];
        id distance = aim[@"max_distance"];
        if ([distance isKindOfClass:NSNumber.class]) profile.maxDistance = [distance floatValue];
    }

    if (![profile validate:error]) return nil;
    return profile;
}

+ (uint32_t)uint32:(id)value fallback:(uint32_t)fallback
{
    if ([value isKindOfClass:NSNumber.class]) return (uint32_t)[value unsignedIntValue];
    return fallback;
}

+ (nullable instancetype)profileFromURL:(NSURL *)url error:(NSError **)error
{
    NSData *data = [NSData dataWithContentsOfURL:url options:0 error:error];
    if (!data) return nil;
    return [self profileFromJSONData:data error:error];
}

- (NSDictionary<NSString *, id> *)dictionaryRepresentation
{
    return @{
        @"process_names": self.processNames ?: @[],
        @"unity_module": self.unityModule ?: @"UnityFramework",
        @"local_player_chain": [self.localPlayerChain dictionaryRepresentation] ?: @{},
        @"entity_list_chain": [self.entityListChain dictionaryRepresentation] ?: @{},
        @"camera_chain": [self.cameraChain dictionaryRepresentation] ?: @{},
        @"list": @{
            @"items": @(self.listItemsOffset),
            @"size": @(self.listSizeOffset),
            @"capacity": @(self.listCapacityOffset),
        },
        @"player": @{
            @"name": @(self.playerNameOffset),
            @"team": @(self.playerTeamOffset),
            @"health": @(self.playerHealthOffset),
            @"max_health": @(self.playerMaxHealthOffset),
            @"position": @(self.playerPositionOffset),
            @"rotation": @(self.playerRotationOffset),
            @"is_dead": @(self.playerIsDeadOffset),
            @"bones": @(self.playerBonesOffset),
            @"bone_stride": @(self.boneStride),
        },
        @"camera": @{
            @"view_matrix": @(self.viewMatrixOffset),
            @"fov": @(self.fovOffset),
        },
        @"aimbot": @{
            @"aim_bone": @(self.aimBoneIndex),
            @"head_bone": @(self.headBoneIndex),
            @"max_distance": @(self.maxDistance),
        },
    };
}

- (NSData *)JSONData
{
    return [NSJSONSerialization dataWithJSONObject:[self dictionaryRepresentation]
                                           options:NSJSONWritingPrettyPrinted
                                             error:nil];
}

- (BOOL)writeToURL:(NSURL *)url error:(NSError **)error
{
    NSData *data = [self JSONData];
    if (!data) {
        if (error) {
            *error = [NSError errorWithDomain:kFFXOffsetsErrorDomain
                                         code:-3
                                     userInfo:@{NSLocalizedDescriptionKey: @"Could not serialise profile."}];
        }
        return NO;
    }
    return [data writeToURL:url options:NSDataWritingAtomic error:error];
}

#pragma mark Validation

- (BOOL)validate:(NSError **)error
{
    NSMutableArray<NSString *> *problems = [NSMutableArray array];

    if (self.processNames.count == 0) {
        [problems addObject:@"process_names is empty"];
    }
    if (self.unityModule.length == 0) {
        [problems addObject:@"unity_module is empty"];
    }
    if (self.listItemsOffset == 0 || self.listSizeOffset == 0) {
        [problems addObject:@"list layout is incomplete"];
    }
    if (self.listItemsOffset % 4 != 0 || self.listSizeOffset % 4 != 0) {
        [problems addObject:@"list offsets are unaligned"];
    }
    if (self.listSizeOffset <= self.listItemsOffset) {
        [problems addObject:@"list size offset must follow items offset"];
    }
    if (self.boneStride == 0 || self.boneStride % 4 != 0) {
        [problems addObject:@"bone_stride must be a non-zero multiple of 4"];
    }
    if (self.maxDistance <= 0) {
        [problems addObject:@"max_distance must be positive"];
    }

    // A chain with a base but no module must not also be empty.
    for (FFXPointerChain *chain in @[ self.localPlayerChain, self.entityListChain, self.cameraChain ]) {
        if (![chain isKindOfClass:FFXPointerChain.class]) {
            [problems addObject:@"a pointer chain is missing"];
            break;
        }
    }

    if (problems.count > 0) {
        if (error) {
            *error = [NSError errorWithDomain:kFFXOffsetsErrorDomain
                                         code:-4
                                     userInfo:@{
                NSLocalizedDescriptionKey: [problems componentsJoinedByString: @"; "],
            }];
        }
        return NO;
    }

    return YES;
}

- (NSString *)summary
{
    BOOL pinned = self.entityListChain.offsets.count > 0;
    return [NSString stringWithFormat:@"%@ · %@ · %@",
            self.unityModule,
            pinned ? @"pinned offsets" : @"auto-resolve",
            [NSString stringWithFormat:@"%.0f m", self.maxDistance / 100.0f]];
}

@end
