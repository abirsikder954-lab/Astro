//
//  FFXAimbot.m
//  3106 — FF External
//

#import "FFXAimbot.h"
#import "FFXHID.h"

#import <float.h>
#import <stdlib.h>
#import <mach/mach_time.h>
#import <math.h>

#pragma mark - Config

@implementation FFXAimbotConfig

- (instancetype)init
{
    if ((self = [super init])) {
        _enabled = NO;
        _fovRadius = 220.0f;
        _smoothing = 6.0f;
        _maxDistance = 250.0f;
        _targetMode = FFXAimTargetModeCrosshair;
        _triggerbot = NO;
        _triggerRadius = 6.0f;
        _humanize = YES;
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone
{
    FFXAimbotConfig *copy = [FFXAimbotConfig new];
    copy.enabled = self.enabled;
    copy.fovRadius = self.fovRadius;
    copy.smoothing = self.smoothing;
    copy.maxDistance = self.maxDistance;
    copy.targetMode = self.targetMode;
    copy.triggerbot = self.triggerbot;
    copy.triggerRadius = self.triggerRadius;
    copy.humanize = self.humanize;
    return copy;
}

@end

#pragma mark - Aimbot

@implementation FFXAimbot {
    FFXWorld *_world;
    FFXHID *_hid;
    FFXPlayer *_target;
    NSUInteger _candidateCount;
    CGPoint _aimPoint;
    BOOL _aiming;
    uint64_t _lastTickHostTime;
}

- (instancetype)initWithWorld:(FFXWorld *)world
{
    if ((self = [super init])) {
        _world = world;
        _hid = [FFXHID sharedHID];
        _config = [FFXAimbotConfig new];
    }
    return self;
}

- (FFXPlayer *)target { return _target; }
- (NSUInteger)candidateCount { return _candidateCount; }

- (NSString *)status
{
    if (!_config.isEnabled) return @"Off";
    if (!_hid.available) return @"Touch injection unavailable";
    if (!_target) return [NSString stringWithFormat:@"Searching · %lu in FOV",
                          (unsigned long)_candidateCount];
    return [NSString stringWithFormat:@"Locked · %@ · %.0fm",
            _target.name ?: @"enemy", _target.distance];
}

#pragma mark - Update

- (void)update
{
    if (!_config.isEnabled) {
        [self reset];
        return;
    }

    if (!_hid.available) {
        [self reset];
        return;
    }

    FFXPlayer *local = _world.localPlayer;
    if (!local) {
        [self reset];
        return;
    }

    CGSize screen = _world.screenSize;
    if (screen.width <= 0 || screen.height <= 0) {
        [self reset];
        return;
    }

    CGPoint crosshair = CGPointMake(screen.width * 0.5, screen.height * 0.5);

    // --- Target selection ---
    FFXPlayer *best = nil;
    float bestScore = FLT_MAX;
    NSUInteger candidates = 0;

    for (FFXPlayer *player in _world.players) {
        if (player.isLocal || player.isDead || !player.onScreen) continue;
        if (player.health <= 0.0f) continue;
        if (player.distance > _config.maxDistance) continue;

        float dx = player.screenPoint.x - crosshair.x;
        float dy = player.screenPoint.y - crosshair.y;
        float screenDistance = sqrtf(dx * dx + dy * dy);
        if (screenDistance > _config.fovRadius) continue;

        candidates++;

        float score;
        switch (_config.targetMode) {
            case FFXAimTargetModeDistance:
                score = player.distance;
                break;
            case FFXAimTargetModeHealth:
                score = player.health;
                break;
            case FFXAimTargetModeCrosshair:
            default:
                score = screenDistance;
                break;
        }

        if (score < bestScore) {
            bestScore = score;
            best = player;
        }
    }

    _candidateCount = candidates;

    if (!best) {
        _target = nil;
        [self releaseAim];
        return;
    }

    _target = best;

    float dx = best.screenPoint.x - crosshair.x;
    float dy = best.screenPoint.y - crosshair.y;
    float distance = sqrtf(dx * dx + dy * dy);

    // --- Triggerbot ---
    if (_config.isTriggerbotEnabled && distance <= _config.triggerRadius) {
        uint64_t now = mach_absolute_time();
        // 80 ms cooldown so a single lock does not machine-gun the tap.
        if (now - _lastTickHostTime > 80000000ULL) {
            _lastTickHostTime = now;
            [_hid tapAt:best.screenPoint];
            _aiming = NO;
        }
        return;
    }

    // --- Aim ---
    float smoothing = MAX(_config.smoothing, 1.0f);
    float stepX = dx / smoothing;
    float stepY = dy / smoothing;

    if (_config.humanize) {
        stepX += ((float)arc4random_uniform(1000) / 1000.0f - 0.5f) * 0.35f;
        stepY += ((float)arc4random_uniform(1000) / 1000.0f - 0.5f) * 0.35f;
    }

    CGPoint next;
    if (!_aiming) {
        // First frame of a lock: plant the finger on the crosshair so the
        // first delta is measured from the centre.
        _aimPoint = crosshair;
        _aiming = YES;
        [_hid touchDownAt:_aimPoint];
        return;
    }

    next.x = _aimPoint.x + stepX;
    next.y = _aimPoint.y + stepY;

    // Keep the synthetic finger inside the screen; a drag that leaves the
    // surface is dropped by the HID stack.
    next.x = MIN(MAX(next.x, 1.0f), screen.width - 1.0f);
    next.y = MIN(MAX(next.y, 1.0f), screen.height - 1.0f);

    if (![_hid touchMoveTo:next]) {
        [self releaseAim];
        return;
    }

    _aimPoint = next;
}

- (void)releaseAim
{
    if (_aiming) {
        [_hid touchUp];
        _aiming = NO;
    }
}

- (void)reset
{
    [self releaseAim];
    _target = nil;
    _candidateCount = 0;
}

- (void)dealloc
{
    [self reset];
}

@end
