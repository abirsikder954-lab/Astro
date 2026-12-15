//
//  FFXScanner.m
//  3106 — FF External
//

#import "FFXScanner.h"
#import "FFXTask.h"

#import <math.h>

#pragma mark - Page cache

/// Random-access reader over a remote address space.
///
/// The structural scan touches the same heap pages thousands of times
/// (every candidate array element, then every field offset). Issuing a
/// `mach_vm_read_overwrite` per hop costs a syscall each and turns a
/// 40-second scan into a 10-minute one, so pages are cached in a small
/// LRU. Sequential region walks stream through it fine.
@interface FFXPageCache : NSObject
- (instancetype)initWithTask:(FFXTask *)task;
- (BOOL)read:(uint64_t)address into:(void *)buffer length:(size_t)length;
- (void)flush;
@end

static const uint64_t kFFXPageSize = 0x10000;     // 64 KiB
static const NSUInteger kFFXMaxPages = 512;       // ~32 MiB resident

@implementation FFXPageCache {
    FFXTask *_task;
    NSMutableDictionary<NSNumber *, NSData *> *_pages;
    NSMutableArray<NSNumber *> *_order;           // oldest first
}

- (instancetype)initWithTask:(FFXTask *)task
{
    if ((self = [super init])) {
        _task = task;
        _pages = [NSMutableDictionary dictionaryWithCapacity:kFFXMaxPages];
        _order = [NSMutableArray arrayWithCapacity:kFFXMaxPages];
    }
    return self;
}

- (void)flush
{
    [_pages removeAllObjects];
    [_order removeAllObjects];
}

- (nullable NSData *)pageAt:(uint64_t)index
{
    NSNumber *key = @(index);
    NSData *page = _pages[key];
    if (page) {
        [_order removeObject:key];
        [_order addObject:key];
        return page;
    }

    NSMutableData *fresh = [NSMutableData dataWithLength:kFFXPageSize];
    if (![_task read:index * kFFXPageSize into:fresh.mutableBytes length:kFFXPageSize]) {
        return nil;
    }

    if (_order.count >= kFFXMaxPages) {
        NSNumber *oldest = _order.firstObject;
        if (oldest) {
            [_pages removeObjectForKey:oldest];
            [_order removeObjectAtIndex:0];
        }
    }

    _pages[key] = fresh;
    [_order addObject:key];
    return fresh;
}

- (BOOL)read:(uint64_t)address into:(void *)buffer length:(size_t)length
{
    if (length == 0) return YES;

    uint8_t *out = (uint8_t *)buffer;
    uint64_t cursor = address;
    size_t remaining = length;
    BOOL any = NO;

    while (remaining > 0) {
        uint64_t index = cursor / kFFXPageSize;
        size_t within = (size_t)(cursor % kFFXPageSize);
        size_t step = MIN(kFFXPageSize - within, (uint64_t)remaining);

        NSData *page = [self pageAt:index];
        if (page) {
            memcpy(out, (const uint8_t *)page.bytes + within, step);
            any = YES;
        } else {
            memset(out, 0, step);
        }

        out += step;
        cursor += step;
        remaining -= step;
    }

    return any;
}

@end

#pragma mark - Address-set helper

/// Sorted, merged readable ranges. Pointer plausibility is the hottest
/// check in the scan, so it runs against this instead of the region list.
@interface FFXAddressSet : NSObject
- (instancetype)initWithRanges:(NSArray<NSValue *> *)ranges;
- (BOOL)contains:(uint64_t)address;
@end

@implementation FFXAddressSet {
    NSMutableData *_starts;
    NSMutableData *_ends;
    NSUInteger _count;
}

- (instancetype)initWithRanges:(NSArray<NSValue *> *)ranges
{
    if ((self = [super init])) {
        NSArray<NSValue *> *sorted = [ranges sortedArrayUsingComparator:^NSComparisonResult(NSValue *a, NSValue *b) {
            FFXAddressRange ra, rb;
            [a getValue:&ra size:sizeof(ra)];
            [b getValue:&rb size:sizeof(rb)];
            if (ra.start < rb.start) return NSOrderedAscending;
            if (ra.start > rb.start) return NSOrderedDescending;
            return NSOrderedSame;
        }];

        NSMutableArray<NSValue *> *merged = [NSMutableArray array];
        FFXAddressRange current = {0, 0};
        BOOL haveCurrent = NO;

        for (NSValue *value in sorted) {
            FFXAddressRange range;
            [value getValue:&range size:sizeof(range)];
            if (!haveCurrent) {
                current = range;
                haveCurrent = YES;
            } else if (range.start <= current.end) {
                current.end = MAX(current.end, range.end);
            } else {
                [merged addObject:[NSValue valueWithBytes:&current objCType:@encode(FFXAddressRange)]];
                current = range;
            }
        }
        if (haveCurrent) {
            [merged addObject:[NSValue valueWithBytes:&current objCType:@encode(FFXAddressRange)]];
        }

        _count = merged.count;
        _starts = [NSMutableData dataWithLength:sizeof(uint64_t) * MAX(_count, (NSUInteger)1)];
        _ends = [NSMutableData dataWithLength:sizeof(uint64_t) * MAX(_count, (NSUInteger)1)];

        uint64_t *starts = _starts.mutableBytes;
        uint64_t *ends = _ends.mutableBytes;
        for (NSUInteger i = 0; i < _count; i++) {
            FFXAddressRange range;
            [merged[i] getValue:&range size:sizeof(range)];
            starts[i] = range.start;
            ends[i] = range.end;
        }
    }
    return self;
}

- (BOOL)contains:(uint64_t)address
{
    if (_count == 0) return NO;

    const uint64_t *starts = _starts.bytes;
    const uint64_t *ends = _ends.bytes;

    NSUInteger low = 0, high = _count - 1;
    while (low <= high) {
        NSUInteger mid = (low + high) / 2;
        if (address < starts[mid]) {
            if (mid == 0) return NO;
            high = mid - 1;
        } else if (address >= ends[mid]) {
            low = mid + 1;
        } else {
            return YES;
        }
    }
    return NO;
}

@end

#pragma mark - Result types

@implementation FFXEntityLayout
@end

@implementation FFXViewMatrix
@end

#pragma mark - Scanner

static inline BOOL FFXFinite(float value)
{
    return isfinite(value) && fabsf(value) < 1e9f;
}

static inline BOOL FFXPlausiblePosition(FFXVector3 v)
{
    if (!FFXFinite(v.x) || !FFXFinite(v.y) || !FFXFinite(v.z)) return NO;
    if (fabsf(v.x) > 500000.0f || fabsf(v.y) > 500000.0f || fabsf(v.z) > 500000.0f) return NO;
    // A player standing at the origin on all three axes is almost always
    // an uninitialised object, not a real entity.
    return !(v.x == 0.0f && v.y == 0.0f && v.z == 0.0f);
}

static inline uint64_t FFXAlign8(uint64_t value) { return value & ~0x7ULL; }

@implementation FFXScanner {
    FFXTask *_task;
}

- (instancetype)initWithTask:(FFXTask *)task
{
    if ((self = [super init])) {
        _task = task;
    }
    return self;
}

#pragma mark - Entity layout

- (nullable FFXEntityLayout *)findEntityLayoutWithHint:(uint64_t)hint
{
    if (!_task.isValid) return nil;

    NSArray<FFXRegion *> *regions = [_task regions];

    // Only writable, readable regions hold managed objects. Executable and
    // read-only mappings are code and constants.
    NSMutableArray<NSValue *> *rwRanges = [NSMutableArray array];
    NSMutableArray<FFXRegion *> *scanRegions = [NSMutableArray array];
    const uint64_t maxRegionSize = 768ULL * 1024 * 1024;

    for (FFXRegion *region in regions) {
        if (!region.isReadable || !region.isWritable) continue;
        if (region.length < 0x1000 || region.length > maxRegionSize) continue;
        FFXAddressRange range = FFXMakeRange(region.startAddress, region.length);
        [rwRanges addObject:[NSValue valueWithBytes:&range objCType:@encode(FFXAddressRange)]];
        [scanRegions addObject:region];
    }

    if (scanRegions.count == 0) return nil;

    FFXAddressSet *addressSet = [[FFXAddressSet alloc] initWithRanges:rwRanges];

    // A pinned address from the profile short-circuits the search.
    if (hint) {
        FFXEntityLayout *pinned = [self validateArrayAt:hint addressSet:addressSet];
        if (pinned) return pinned;
    }

    FFXPageCache *cache = [[FFXPageCache alloc] initWithTask:_task];

    const size_t chunkSize = 8 * 1024 * 1024;
    NSMutableData *chunk = [NSMutableData dataWithLength:chunkSize];
    FFXEntityLayout *best = nil;

    NSUInteger candidatesTried = 0;
    const NSUInteger candidateBudget = 60000;

    for (FFXRegion *region in scanRegions) {
        uint64_t cursor = region.startAddress;
        while (cursor < region.endAddress && candidatesTried < candidateBudget) {
            size_t want = (size_t)MIN((uint64_t)chunkSize, region.endAddress - cursor);
            if (![cache read:cursor into:chunk.mutableBytes length:want]) break;

            const uint8_t *bytes = chunk.bytes;
            size_t limit = want >= 8 ? want - 8 : 0;

            for (size_t offset = 0; offset < limit; offset += 8) {
                uint64_t candidate = 0;
                memcpy(&candidate, bytes + offset, sizeof(candidate));
                candidate = FFXAlign8(candidate);

                if (candidate < 0x100000000ULL) continue;
                if (![addressSet contains:candidate]) continue;

                candidatesTried++;

                FFXEntityLayout *layout = [self validateArrayAt:candidate addressSet:addressSet];
                if (!layout) continue;

                if (!best || layout.confidence > best.confidence) {
                    best = layout;
                }
                // A confident hit with a healthy entity count ends the
                // scan; anything weaker keeps looking for a better one.
                if (best.confidence >= 0.85 && best.count >= 3) {
                    [self inferFieldLayout:best cache:cache addressSet:addressSet];
                    return best;
                }
                if (candidatesTried >= candidateBudget) break;
            }

            cursor += want;
        }

        if (best && best.confidence >= 0.85) break;
    }

    if (best) {
        [self inferFieldLayout:best cache:cache addressSet:addressSet];
    }
    return best;
}

/// Verifies that `address` is an array of `Player *` and returns the run.
- (nullable FFXEntityLayout *)validateArrayAt:(uint64_t)address
                                   addressSet:(FFXAddressSet *)addressSet
{
    if (![addressSet contains:address]) return nil;

    const NSUInteger maxEntries = 128;
    uint64_t pointers[128] = {0};
    NSUInteger length = (NSUInteger)(kFFXPageSize * 2);   // bound the read
    size_t toRead = MIN((size_t)maxEntries * 8, (size_t)length);

    uint8_t buffer[128 * 8] = {0};
    if (![_task read:address into:buffer length:toRead]) return nil;

    NSUInteger count = 0;
    uint64_t klass = 0;
    NSUInteger zeroRun = 0;

    for (NSUInteger i = 0; i < maxEntries; i++) {
        uint64_t pointer = 0;
        memcpy(&pointer, buffer + i * 8, sizeof(pointer));
        pointer = FFXAlign8(pointer);

        if (pointer == 0) {
            zeroRun++;
            if (count >= 1) break;         // end of a short list
            if (zeroRun > 1) return nil;    // not a list
            continue;
        }

        if (![addressSet contains:pointer]) break;

        uint64_t candidateKlass = 0;
        if (![_task read:pointer into:&candidateKlass length:sizeof(candidateKlass)]) break;
        if (candidateKlass < 0x100000000ULL) break;

        if (count == 0) {
            klass = candidateKlass;
        } else if (candidateKlass != klass) {
            break;                          // different class → not our list
        }

        pointers[count++] = pointer;
    }

    if (count < 2) return nil;

    FFXEntityLayout *layout = [FFXEntityLayout new];
    layout.itemsAddress = address;
    layout.klass = klass;

    NSMutableArray<NSNumber *> *objects = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i = 0; i < count; i++) {
        [objects addObject:@(pointers[i])];
    }
    layout.objects = objects;
    layout.count = count;

    // Untuned confidence: longer, denser lists that also contain a
    // plausible world position are almost certainly the entity array.
    double confidence = MIN(0.55 + 0.05 * (double)count, 0.75);

    NSUInteger positionLike = 0;
    for (NSNumber *number in objects) {
        for (uint32_t offset = 0x0; offset < 0x600; offset += 8) {
            FFXVector3 v = [_task readVector3:number.unsignedLongLongValue + offset];
            if (FFXPlausiblePosition(v)) {
                positionLike++;
                break;
            }
        }
    }
    confidence += 0.25 * ((double)positionLike / (double)count);
    layout.confidence = MIN(confidence, 1.0);

    return layout;
}

/// Infers which field offset holds which value.
///
/// Ordering matters: `name` is the only field with a strong structural
/// signature (a pointer to a length-prefixed UTF-16 string), so it is
/// resolved first and then excluded from the numeric search. Position comes
/// next because a spread of distinct vectors is hard to fake.
- (void)inferFieldLayout:(FFXEntityLayout *)layout
                   cache:(FFXPageCache *)cache
              addressSet:(FFXAddressSet *)addressSet
{
    NSArray<NSNumber *> *objects = layout.objects;
    if (objects.count < 2) return;

    const uint32_t stride = 4;
    const uint32_t limit = 0x800;

    // --- Name ---
    for (uint32_t offset = 0x8; offset < limit; offset += stride) {
        NSUInteger valid = 0;
        for (NSNumber *number in objects) {
            uint64_t pointer = [_task readU64:number.unsignedLongLongValue + offset];
            pointer = FFXAlign8(pointer);
            if (pointer < 0x100000000ULL || ![addressSet contains:pointer]) continue;

            int32_t length = [_task readS32:pointer + 0x10];
            if (length <= 0 || length > 48) continue;

            uint16_t first = 0;
            if (![_task read:pointer + 0x14 into:&first length:sizeof(first)]) continue;
            // Printable ASCII in the low byte, zero high byte.
            if ((first & 0x00FF) < 0x20 || (first & 0x00FF) > 0x7E) continue;
            if ((first & 0xFF00) != 0) continue;

            valid++;
        }
        if (valid == objects.count) {
            layout.nameOffset = offset;
            break;
        }
    }

    // --- Position ---
    uint32_t bestPositionOffset = 0;
    NSUInteger bestPositionScore = 0;
    for (uint32_t offset = 0x8; offset < limit; offset += stride) {
        if (offset == layout.nameOffset) continue;

        NSUInteger valid = 0;
        FFXVector3 first = {0, 0, 0};
        BOOL varied = NO;

        for (NSNumber *number in objects) {
            FFXVector3 v = [_task readVector3:number.unsignedLongLongValue + offset];
            if (!FFXPlausiblePosition(v)) break;
            if (valid == 0) {
                first = v;
            } else if (fabsf(v.x - first.x) > 1.0f || fabsf(v.z - first.z) > 1.0f) {
                varied = YES;
            }
            valid++;
        }

        if (valid == objects.count && (varied || objects.count == 1)) {
            if (valid > bestPositionScore) {
                bestPositionScore = valid;
                bestPositionOffset = offset;
            }
        }
    }
    layout.positionOffset = bestPositionOffset;

    // --- Health / max health ---
    // A health pair is two adjacent floats in (0, 2000] where at least one
    // object is above 50 (spawned, healthy) and health <= max health.
    for (uint32_t offset = 0x8; offset < limit; offset += stride) {
        if (offset == layout.positionOffset || offset == layout.nameOffset) continue;

        NSUInteger valid = 0;
        BOOL sawHealthy = NO;
        for (NSNumber *number in objects) {
            float health = [_task readFloat:number.unsignedLongLongValue + offset];
            float maxHealth = [_task readFloat:number.unsignedLongLongValue + offset + 4];
            if (!FFXFinite(health) || !FFXFinite(maxHealth)) break;
            if (health < 0.0f || maxHealth <= 0.0f || maxHealth > 2000.0f) break;
            if (health > maxHealth + 0.5f) break;
            if (health > 50.0f) sawHealthy = YES;
            valid++;
        }

        if (valid == objects.count && sawHealthy) {
            layout.healthOffset = offset;
            layout.maxHealthOffset = offset + 4;
            break;
        }
    }

    // --- Team ---
    for (uint32_t offset = 0x8; offset < limit; offset += stride) {
        if (offset == layout.positionOffset ||
            offset == layout.nameOffset ||
            offset == layout.healthOffset) continue;

        NSUInteger valid = 0;
        BOOL varied = NO;
        int32_t firstTeam = 0;

        for (NSNumber *number in objects) {
            int32_t team = [_task readS32:number.unsignedLongLongValue + offset];
            if (team < 0 || team > 100) break;
            if (valid == 0) firstTeam = team;
            else if (team != firstTeam) varied = YES;
            valid++;
        }

        if (valid == objects.count && varied) {
            layout.teamOffset = offset;
            break;
        }
    }

    // --- Dead flag (0/1 byte, exercised if any entity is down) ---
    for (uint32_t offset = 0x8; offset < limit; offset += 1) {
        if (offset == layout.positionOffset ||
            offset == layout.nameOffset ||
            offset == layout.healthOffset ||
            offset == layout.teamOffset) continue;

        NSUInteger valid = 0;
        BOOL sawDead = NO;
        for (NSNumber *number in objects) {
            uint8_t value = [_task readU8:number.unsignedLongLongValue + offset];
            if (value > 1) break;
            if (value == 1) sawDead = YES;
            valid++;
        }

        if (valid == objects.count && sawDead) {
            layout.deadOffset = offset;
            break;
        }
    }
}

#pragma mark - View matrix

- (nullable FFXViewMatrix *)findViewMatrixProjectingPositions:(NSArray<NSValue *> *)positions
{
    if (positions.count == 0 || !_task.isValid) return nil;

    NSArray<FFXRegion *> *regions = [_task regions];
    FFXPageCache *cache = [[FFXPageCache alloc] initWithTask:_task];

    const size_t chunkSize = 2 * 1024 * 1024;
    NSMutableData *chunk = [NSMutableData dataWithLength:chunkSize];

    FFXViewMatrix *best = nil;
    const NSUInteger needed = MAX((NSUInteger)2, (NSUInteger)ceil(positions.count * 0.6));

    for (FFXRegion *region in regions) {
        if (!region.isReadable || region.length < 0x40) continue;
        if (region.length > 512ULL * 1024 * 1024) continue;

        uint64_t cursor = region.startAddress;
        while (cursor < region.endAddress) {
            size_t want = (size_t)MIN((uint64_t)chunkSize, region.endAddress - cursor);
            if (![cache read:cursor into:chunk.mutableBytes length:want]) break;

            const float *floats = chunk.bytes;
            size_t limit = want >= 64 ? (want - 64) / 4 : 0;

            for (size_t i = 0; i < limit; i += 4) {
                const float *m = floats + i;

                if (fabsf(m[15] - 1.0f) > 0.001f) continue;
                if (fabsf(m[3]) > 0.001f || fabsf(m[7]) > 0.001f || fabsf(m[11]) > 0.001f) continue;
                if (fabsf(m[0]) < 1e-6f || fabsf(m[5]) < 1e-6f) continue;

                BOOL finite = YES;
                for (int k = 0; k < 16; k++) {
                    if (!FFXFinite(m[k])) { finite = NO; break; }
                }
                if (!finite) continue;

                NSUInteger projected = 0;
                for (NSValue *value in positions) {
                    FFXVector3 world;
                    [value getValue:&world size:sizeof(world)];

                    float clipX = m[0] * world.x + m[4] * world.y + m[8]  * world.z + m[12];
                    float clipY = m[1] * world.x + m[5] * world.y + m[9]  * world.z + m[13];
                    float clipW = m[3] * world.x + m[7] * world.y + m[11] * world.z + m[15];

                    if (clipW <= 0.01f) continue;

                    float ndcX = clipX / clipW;
                    float ndcY = clipY / clipW;
                    if (fabsf(ndcX) > 2.0f || fabsf(ndcY) > 2.0f) continue;

                    projected++;
                }

                if (projected < needed) continue;

                double confidence = (double)projected / (double)positions.count;

                FFXViewMatrix *candidate = [FFXViewMatrix new];
                candidate.address = cursor + i * 4;
                memcpy(candidate.matrix, m, sizeof(float) * 16);
                candidate.confidence = confidence;

                if (!best || confidence > best.confidence) {
                    best = candidate;
                }
            }

            cursor += want;
        }

        if (best && best.confidence >= 0.99) break;
    }

    return best;
}

#pragma mark - Helpers

+ (BOOL)readPosition:(FFXVector3 *)out fromTask:(FFXTask *)task address:(uint64_t)address
{
    FFXVector3 v = [task readVector3:address];
    if (!FFXPlausiblePosition(v)) return NO;
    if (out) *out = v;
    return YES;
}

@end
