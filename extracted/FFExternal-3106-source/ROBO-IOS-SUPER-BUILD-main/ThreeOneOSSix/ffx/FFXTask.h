//
//  FFXTask.h
//  3106 — FF External
//
//  Thin, allocation-free wrapper over the game's Mach task port.
//  Everything is bounds-checked by the kernel (mach_vm_read_overwrite
//  returns an error on an unmapped page), so callers can probe
//  speculative addresses without crashing the host app.
//

#import <Foundation/Foundation.h>
#import <mach/mach.h>

NS_ASSUME_NONNULL_BEGIN

typedef struct { float x, y; } FFXVector2;
typedef struct { float x, y, z; } FFXVector3;

/// Half-open address range `[start, end)`.
typedef struct { uint64_t start; uint64_t end; } FFXAddressRange;

static inline FFXAddressRange FFXMakeRange(uint64_t start, uint64_t length)
{
    FFXAddressRange r = { start, start + length };
    return r;
}

static inline BOOL FFXRangeContains(FFXAddressRange range, uint64_t address)
{
    return address >= range.start && address < range.end;
}

#pragma mark - Descriptors

@interface FFXRegion : NSObject
@property (nonatomic, readonly) uint64_t startAddress;
@property (nonatomic, readonly) uint64_t endAddress;
@property (nonatomic, readonly) vm_prot_t protection;
@property (nonatomic, readonly) uint64_t length;
@property (nonatomic, readonly, getter=isReadable) BOOL readable;
@property (nonatomic, readonly, getter=isWritable) BOOL writable;
@property (nonatomic, readonly, getter=isExecutable) BOOL executable;
@end

@interface FFXModule : NSObject
@property (nonatomic, readonly) uint64_t loadAddress;
@property (nonatomic, readonly) uint64_t size;
@property (nonatomic, copy, readonly) NSString *path;
@property (nonatomic, copy, readonly) NSString *name;
- (BOOL)containsAddress:(uint64_t)address;
@end

#pragma mark - Task

@interface FFXTask : NSObject

- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithTaskPort:(mach_port_t)port pid:(int)pid NS_DESIGNATED_INITIALIZER;

@property (nonatomic, readonly) mach_port_t port;
@property (nonatomic, readonly) int pid;
@property (nonatomic, readonly, getter=isValid) BOOL valid;

/// Releases the task port. Every later call returns NO / 0.
- (void)invalidate;

#pragma mark Raw memory

- (BOOL)read:(uint64_t)address into:(void *)buffer length:(size_t)length;
- (BOOL)write:(uint64_t)address from:(const void *)buffer length:(size_t)length;

/// Zero-fills when the page is unmapped, so a bad offset degrades to
/// "looks empty" instead of an exception. Prefer the `BOOL` variants when
/// the caller needs to tell a genuine zero from a fault.
- (uint8_t)readU8:(uint64_t)address;
- (uint16_t)readU16:(uint64_t)address;
- (uint32_t)readU32:(uint64_t)address;
- (int32_t)readS32:(uint64_t)address;
- (uint64_t)readU64:(uint64_t)address;
- (int64_t)readS64:(uint64_t)address;
- (float)readFloat:(uint64_t)address;
- (double)readDouble:(uint64_t)address;
- (FFXVector2)readVector2:(uint64_t)address;
- (FFXVector3)readVector3:(uint64_t)address;

- (BOOL)writeU8:(uint64_t)address value:(uint8_t)value;
- (BOOL)writeU32:(uint64_t)address value:(uint32_t)value;
- (BOOL)writeU64:(uint64_t)address value:(uint64_t)value;
- (BOOL)writeFloat:(uint64_t)address value:(float)value;

#pragma mark Strings

/// NUL-terminated UTF-8, or nil when the page faults or the string runs
/// past `maxLength`.
- (nullable NSString *)readCString:(uint64_t)address maxLength:(NSUInteger)maxLength;

/// Unity/il2cpp `System.String`: length at +0x10, UTF-16 payload at +0x14.
- (nullable NSString *)readUnityString:(uint64_t)address maxLength:(NSUInteger)maxLength;

#pragma mark Layout

/// Every region in the target, ordered by address.
- (NSArray<FFXRegion *> *)regions;

/// Loaded images, ordered by load address.
- (NSArray<FFXModule *> *)modules;

/// Load address of the first image whose file name matches (case
/// insensitive, `.dylib` / `.framework` suffix optional). 0 when absent.
- (uint64_t)baseAddressOfModuleNamed:(NSString *)name;

#pragma mark Scanning

/// Byte-pattern scan. `mask` may be nil (exact match), shorter than the
/// pattern (remainder exact), or `"xx??x?"` style where any character
/// other than `x` / `X` is a wildcard.
- (uint64_t)findPattern:(NSData *)pattern
                   mask:(nullable NSString *)mask
                inRange:(FFXAddressRange)range;

/// AOB scan across every readable region. Stops at the first hit.
- (uint64_t)findPatternAnywhere:(NSData *)pattern mask:(nullable NSString *)mask;

@end

NS_ASSUME_NONNULL_END
