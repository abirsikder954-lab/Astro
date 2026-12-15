//
//  FFXWorld.m
//  3106 — FF External
//

#import "FFXWorld.h"

#import <float.h>
#import <math.h>
#import <UIKit/UIKit.h>

static NSString *const kFFXWorldErrorDomain = @"FFXWorld";

#pragma mark - Entity

@implementation FFXPlayer

- (float)healthFraction
{
    if (self.maxHealth <= 0.0f) return 0.0f;
    float fraction = self.health / self.maxHealth;
    return MIN(MAX(fraction, 0.0f), 1.0f);
}

- (NSString *)description
{
    return [NSString stringWithFormat:@"<FFXPlayer %@ team=%d hp=%.0f/%.0f d=%.1fm %@>",
            self.name ?: @"?", self.team, self.health, self.maxHealth, self.distance,
            self.isLocal ? @"(local)" : @""];
}

@end

#pragma mark - World

@implementation FFXWorld {
    FFXScanner *_scanner;
    FFXEntityLayout *_layout;
    FFXViewMatrix *_view;
    NSMutableArray<FFXPlayer *> *_players;
    FFXPlayer *_localPlayer;
    float _viewMatrix[16];
    BOOL _hasViewMatrix;
}

- (instancetype)initWithTask:(FFXTask *)task offsets:(FFXOffsets *)offsets
{
    if ((self = [super init])) {
        _task = task;
        _offsets = offsets;
        _scanner = [[FFXScanner alloc] initWithTask:task];
        _players = [NSMutableArray array];
        // Replaced with the live bounds on the main thread by the
        // controller before the scan starts; reading UIScreen from
        // this queue would be a main-thread-only violation.
        _screenSize = CGSizeMake(390.0, 844.0);
        memset(_viewMatrix, 0, sizeof(_viewMatrix));
    }
    return self;
}

#pragma mark Accessors

- (NSArray<FFXPlayer *> *)players { return [_players copy]; }
- (FFXPlayer *)localPlayer { return _localPlayer; }
- (BOOL)hasViewMatrix { return _hasViewMatrix; }
- (uint64_t)entityItemsAddress { return _layout.itemsAddress; }
- (uint64_t)entityKlass { return _layout.klass; }

- (const float *)viewMatrixBytes { return _viewMatrix; }

- (FFXVector3)cameraPosition
{
    if (!_hasViewMatrix) return (FFXVector3){0, 0, 0};

    // Column-major world→view matrix: the rotation is the upper-left 3×3,
    // the translation is the last column. Camera world position is
    // -Rᵀ · t.
    const float *m = _viewMatrix;
    float tx = m[12], ty = m[13], tz = m[14];

    FFXVector3 camera;
    camera.x = -(m[0] * tx + m[1] * ty + m[2]  * tz);
    camera.y = -(m[4] * tx + m[5] * ty + m[6]  * tz);
    camera.z = -(m[8] * tx + m[9] * ty + m[10] * tz);
    return camera;
}

- (NSString *)layoutSummary
{
    if (!_layout) return @"not attached";

    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    [parts addObject:[NSString stringWithFormat:@"%lu entities", (unsigned long)_layout.count]];
    if (_layout.positionOffset) [parts addObject:[NSString stringWithFormat:@"pos %#x", _layout.positionOffset]];
    if (_layout.healthOffset)   [parts addObject:[NSString stringWithFormat:@"hp %#x", _layout.healthOffset]];
    if (_layout.teamOffset)     [parts addObject:[NSString stringWithFormat:@"team %#x", _layout.teamOffset]];
    if (_layout.nameOffset)     [parts addObject:[NSString stringWithFormat:@"name %#x", _layout.nameOffset]];
    [parts addObject:_hasViewMatrix ? @"matrix ok" : @"no matrix"];
    return [parts componentsJoinedByString:@" · "];
}

#pragma mark Lifecycle

- (BOOL)attachWithError:(NSError **)error
{
    if (!_task.isValid) {
        if (error) *error = [self errorWithMessage:@"Task port is not valid."];
        return NO;
    }

    [self detach];

    uint64_t moduleBase = [_task baseAddressOfModuleNamed:_offsets.unityModule];
    uint64_t hint = 0;

    if (_offsets.entityListChain.offsets.count > 0) {
        hint = [_offsets.entityListChain resolveInTask:_task moduleBase:moduleBase];
    }

    _layout = [_scanner findEntityLayoutWithHint:hint];
    if (!_layout || _layout.count == 0) {
        if (error) {
            *error = [self errorWithMessage:
                      @"Could not locate the entity array. Start a match, then attach again."];
        }
        return NO;
    }

    // Adopt whatever the scanner inferred for fields the profile left at 0.
    if (_offsets.playerPositionOffset == 0) _offsets.playerPositionOffset = _layout.positionOffset;
    if (_offsets.playerHealthOffset == 0)   _offsets.playerHealthOffset = _layout.healthOffset;
    if (_offsets.playerMaxHealthOffset == 0) _offsets.playerMaxHealthOffset = _layout.maxHealthOffset;
    if (_offsets.playerTeamOffset == 0)     _offsets.playerTeamOffset = _layout.teamOffset;
    if (_offsets.playerNameOffset == 0)     _offsets.playerNameOffset = _layout.nameOffset;
    if (_offsets.playerIsDeadOffset == 0)   _offsets.playerIsDeadOffset = _layout.deadOffset;

    // The projection is discovered against the positions we just read.
    NSMutableArray<NSValue *> *positions = [NSMutableArray arrayWithCapacity:_layout.count];
    for (NSNumber *number in _layout.objects) {
        FFXVector3 v = [_task readVector3:number.unsignedLongLongValue + _offsets.playerPositionOffset];
        [positions addObject:[NSValue valueWithBytes:&v objCType:@encode(FFXVector3)]];
    }

    _view = [_scanner findViewMatrixProjectingPositions:positions];
    if (_view) {
        memcpy(_viewMatrix, _view.matrix, sizeof(_viewMatrix));
        _hasViewMatrix = YES;
    } else {
        _hasViewMatrix = NO;
    }

    return [self refresh];
}

- (void)detach
{
    _layout = nil;
    _view = nil;
    _hasViewMatrix = NO;
    [_players removeAllObjects];
    _localPlayer = nil;
    memset(_viewMatrix, 0, sizeof(_viewMatrix));
}

#pragma mark Refresh

- (BOOL)refresh
{
    if (!_task.isValid || !_layout) return NO;

    // Re-read the live count from the List and shrink if the array did.
    uint64_t listObject = _layout.itemsAddress - _offsets.listItemsOffset;
    uint32_t liveCount = [_task readU32:listObject + _offsets.listSizeOffset];
    if (liveCount == 0 || liveCount > 512) return NO;

    NSUInteger count = MIN((NSUInteger)liveCount, _layout.objects.count);
    if (count == 0) return NO;

    NSMutableArray<FFXPlayer *> *fresh = [NSMutableArray arrayWithCapacity:count];
    uint64_t previousKlass = _layout.klass;

    for (NSUInteger i = 0; i < count; i++) {
        uint64_t object = [_layout.objects[i] unsignedLongLongValue];

        // If the list reallocated, the cached pointers are stale. Bail out
        // and let the caller re-attach.
        uint64_t klass = [_task readU64:object];
        if (klass != previousKlass) {
            return NO;
        }

        FFXPlayer *player = [FFXPlayer new];
        player.address = object;

        if (_offsets.playerPositionOffset) {
            player.position = [_task readVector3:object + _offsets.playerPositionOffset];
        }
        if (_offsets.playerHealthOffset) {
            player.health = [_task readFloat:object + _offsets.playerHealthOffset];
        }
        if (_offsets.playerMaxHealthOffset) {
            player.maxHealth = [_task readFloat:object + _offsets.playerMaxHealthOffset];
        }
        if (_offsets.playerTeamOffset) {
            player.team = [_task readS32:object + _offsets.playerTeamOffset];
        }
        if (_offsets.playerIsDeadOffset) {
            player.dead = [_task readU8:object + _offsets.playerIsDeadOffset] != 0;
        }
        if (_offsets.playerNameOffset) {
            uint64_t namePointer = [_task readU64:object + _offsets.playerNameOffset];
            if (namePointer > 0x100000000ULL) {
                player.name = [_task readUnityString:namePointer maxLength:48];
            }
        }

        [fresh addObject:player];
    }

    // The local player is the entity closest to the camera; falling back
    // to the first entity keeps a single-entry list usable.
    FFXVector3 camera = _hasViewMatrix ? self.cameraPosition : (FFXVector3){0, 0, 0};
    FFXPlayer *local = nil;
    float bestDistance = FLT_MAX;

    for (FFXPlayer *player in fresh) {
        float dx = player.position.x - camera.x;
        float dy = player.position.y - camera.y;
        float dz = player.position.z - camera.z;
        float distance = sqrtf(dx * dx + dy * dy + dz * dz);
        if (distance < bestDistance) {
            bestDistance = distance;
            local = player;
        }
    }

    if (!local && fresh.count > 0) {
        local = fresh.firstObject;
        bestDistance = 0.0f;
    }

    local.local = YES;
    _localPlayer = local;

    FFXVector3 localOrigin = local.position;
    for (FFXPlayer *player in fresh) {
        float dx = player.position.x - localOrigin.x;
        float dy = player.position.y - localOrigin.y;
        float dz = player.position.z - localOrigin.z;
        player.distance = sqrtf(dx * dx + dy * dy + dz * dz) / 100.0f;   // cm → m

        CGPoint projected = CGPointZero;
        BOOL onScreen = [self projectWorld:player.position
                                  toScreen:&projected
                                     depth:NULL];
        player.screenPoint = projected;
        player.onScreen = onScreen;
    }

    _players = fresh;
    return YES;
}

#pragma mark Projection

- (BOOL)projectWorld:(FFXVector3)world
            toScreen:(CGPoint *)screen
               depth:(float *)depth
{
    if (!_hasViewMatrix) return NO;

    const float *m = _viewMatrix;

    // Column-major: v' = M · v.
    float clipX = m[0] * world.x + m[4] * world.y + m[8]  * world.z + m[12];
    float clipY = m[1] * world.x + m[5] * world.y + m[9]  * world.z + m[13];
    float clipW = m[3] * world.x + m[7] * world.y + m[11] * world.z + m[15];

    if (depth) *depth = clipW;
    if (clipW <= 0.01f) return NO;

    float ndcX = clipX / clipW;
    float ndcY = clipY / clipW;

    if (fabsf(ndcX) > 1.5f || fabsf(ndcY) > 1.5f) return NO;

    CGSize size = self.screenSize;
    if (size.width <= 0 || size.height <= 0) return NO;

    CGPoint point;
    point.x = (ndcX * 0.5f + 0.5f) * size.width;
    point.y = (1.0f - (ndcY * 0.5f + 0.5f)) * size.height;

    if (screen) *screen = point;
    return YES;
}

#pragma mark Helpers

- (NSError *)errorWithMessage:(NSString *)message
{
    return [NSError errorWithDomain:kFFXWorldErrorDomain
                               code:-1
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

@end
