//
//  FFXTask.m
//  3106 — FF External
//

#import "FFXTask.h"

#import <malloc/malloc.h>
#import <string.h>

// Mach-O constants (kept local so the module does not pull in
// <mach-o/loader.h>'s C++ guards in a mixed build).
static const uint32_t kFFXLCSeGment64 = 0x19;

#pragma mark - Descriptors

@interface FFXRegion ()
@property (nonatomic, readwrite) uint64_t startAddress;
@property (nonatomic, readwrite) uint64_t endAddress;
@property (nonatomic, readwrite) vm_prot_t protection;
@end

@implementation FFXRegion
- (uint64_t)length { return self.endAddress - self.startAddress; }
- (BOOL)isReadable   { return (self.protection & VM_PROT_READ) != 0; }
- (BOOL)isWritable   { return (self.protection & VM_PROT_WRITE) != 0; }
- (BOOL)isExecutable { return (self.protection & VM_PROT_EXECUTE) != 0; }
- (NSString *)description
{
    return [NSString stringWithFormat:@"<FFXRegion %#llx-%#llx %c%c%c>",
            self.startAddress, self.endAddress,
            [self isReadable] ? 'r' : '-',
            [self isWritable] ? 'w' : '-',
            [self isExecutable] ? 'x' : '-'];
}
@end

@interface FFXModule ()
@property (nonatomic, readwrite) uint64_t loadAddress;
@property (nonatomic, readwrite) uint64_t size;
@property (nonatomic, copy, readwrite) NSString *path;
@property (nonatomic, copy, readwrite) NSString *name;
@end

@implementation FFXModule
- (BOOL)containsAddress:(uint64_t)address
{
    return address >= self.loadAddress && address < self.loadAddress + self.size;
}
- (NSString *)description
{
    return [NSString stringWithFormat:@"<FFXModule %@ %#llx+%#llx>",
            self.name, self.loadAddress, self.size];
}
@end

#pragma mark - Task

@implementation FFXTask {
    BOOL _valid;
}

- (instancetype)initWithTaskPort:(mach_port_t)port pid:(int)pid
{
    if ((self = [super init])) {
        _port = port;
        _pid = pid;
        _valid = (port != MACH_PORT_NULL);
    }
    return self;
}

- (void)dealloc
{
    [self invalidate];
}

- (void)invalidate
{
    if (_valid && _port != MACH_PORT_NULL) {
        mach_port_deallocate(mach_task_self(), _port);
    }
    _valid = NO;
    _port = MACH_PORT_NULL;
}

- (BOOL)isValid { return _valid; }

#pragma mark Raw memory

- (BOOL)read:(uint64_t)address into:(void *)buffer length:(size_t)length
{
    if (!_valid || buffer == NULL || length == 0) return NO;

    mach_vm_size_t outSize = 0;
    mach_vm_address_t dst = (mach_vm_address_t)(uintptr_t)buffer;
    kern_return_t kr = mach_vm_read_overwrite(_port,
                                              (mach_vm_address_t)address,
                                              (mach_vm_size_t)length,
                                              dst,
                                              &outSize);
    if (kr == KERN_SUCCESS && outSize == length) return YES;

    // A range straddling into an unmapped page fails as a whole. Fall back
    // to page granularity so a valid prefix still gets copied, and
    // zero-fill the holes. This is what makes speculative reads safe.
    uint8_t *out = (uint8_t *)buffer;
    const uint64_t pageSize = 0x4000;
    uint64_t cursor = address;
    uint64_t remaining = length;
    BOOL any = NO;

    while (remaining > 0) {
        uint64_t pageRemaining = pageSize - (cursor % pageSize);
        uint64_t step = MIN(pageRemaining, remaining);
        mach_vm_size_t stepOut = 0;
        kern_return_t stepKR = mach_vm_read_overwrite(_port,
                                                      (mach_vm_address_t)cursor,
                                                      (mach_vm_size_t)step,
                                                      (mach_vm_address_t)(uintptr_t)out,
                                                      &stepOut);
        if (stepKR != KERN_SUCCESS || stepOut != step) {
            memset(out, 0, (size_t)step);
        } else {
            any = YES;
        }
        out += step;
        cursor += step;
        remaining -= step;
    }

    return any;
}

- (BOOL)write:(uint64_t)address from:(const void *)buffer length:(size_t)length
{
    if (!_valid || buffer == NULL || length == 0) return NO;
    kern_return_t kr = mach_vm_write(_port,
                                     (mach_vm_address_t)address,
                                     (vm_offset_t)(uintptr_t)buffer,
                                     (mach_msg_type_number_t)length);
    return kr == KERN_SUCCESS;
}

- (uint8_t)readU8:(uint64_t)address
{
    uint8_t v = 0; [self read:address into:&v length:sizeof(v)]; return v;
}

- (uint16_t)readU16:(uint64_t)address
{
    uint16_t v = 0; [self read:address into:&v length:sizeof(v)]; return v;
}

- (uint32_t)readU32:(uint64_t)address
{
    uint32_t v = 0; [self read:address into:&v length:sizeof(v)]; return v;
}

- (int32_t)readS32:(uint64_t)address
{
    int32_t v = 0; [self read:address into:&v length:sizeof(v)]; return v;
}

- (uint64_t)readU64:(uint64_t)address
{
    uint64_t v = 0; [self read:address into:&v length:sizeof(v)]; return v;
}

- (int64_t)readS64:(uint64_t)address
{
    int64_t v = 0; [self read:address into:&v length:sizeof(v)]; return v;
}

- (float)readFloat:(uint64_t)address
{
    float v = 0; [self read:address into:&v length:sizeof(v)]; return v;
}

- (double)readDouble:(uint64_t)address
{
    double v = 0; [self read:address into:&v length:sizeof(v)]; return v;
}

- (FFXVector2)readVector2:(uint64_t)address
{
    FFXVector2 v = {0, 0};
    [self read:address into:&v length:sizeof(v)];
    return v;
}

- (FFXVector3)readVector3:(uint64_t)address
{
    FFXVector3 v = {0, 0, 0};
    [self read:address into:&v length:sizeof(v)];
    return v;
}

- (BOOL)writeU8:(uint64_t)address value:(uint8_t)value
{
    return [self write:address from:&value length:sizeof(value)];
}

- (BOOL)writeU32:(uint64_t)address value:(uint32_t)value
{
    return [self write:address from:&value length:sizeof(value)];
}

- (BOOL)writeU64:(uint64_t)address value:(uint64_t)value
{
    return [self write:address from:&value length:sizeof(value)];
}

- (BOOL)writeFloat:(uint64_t)address value:(float)value
{
    return [self write:address from:&value length:sizeof(value)];
}

#pragma mark Strings

- (nullable NSString *)readCString:(uint64_t)address maxLength:(NSUInteger)maxLength
{
    if (!_valid || address < 0x1000 || maxLength == 0) return nil;

    const NSUInteger chunk = 128;
    NSMutableData *accumulated = [NSMutableData dataWithCapacity:MIN(maxLength, chunk)];
    NSUInteger remaining = maxLength;

    while (remaining > 0 && accumulated.length < maxLength) {
        NSUInteger step = MIN(chunk, remaining);
        char buffer[128] = {0};
        if (![self read:address + accumulated.length into:buffer length:step]) break;

        size_t len = strnlen(buffer, step);
        [accumulated appendBytes:buffer length:len];
        if (len < step) break;              // NUL found
        remaining -= step;
    }

    if (accumulated.length == 0) return nil;

    // Unity strings are frequently UTF-8 even when the type is System.String;
    // fall back to Latin-1 so a malformed name never comes back as nil.
    NSString *result = [[NSString alloc] initWithData:accumulated encoding:NSUTF8StringEncoding];
    if (!result) {
        result = [[NSString alloc] initWithData:accumulated encoding:NSISOLatin1StringEncoding];
    }
    return result;
}

- (nullable NSString *)readUnityString:(uint64_t)address maxLength:(NSUInteger)maxLength
{
    if (!_valid || address < 0x1000) return nil;

    int32_t length = [self readS32:address + 0x10];
    if (length <= 0 || (NSUInteger)length > maxLength) return nil;

    NSUInteger byteCount = (NSUInteger)length * 2;
    NSMutableData *utf16 = [NSMutableData dataWithLength:byteCount];
    if (![self read:address + 0x14 into:utf16.mutableBytes length:byteCount]) return nil;

    // Trim a trailing NUL if the engine stores one.
    if (byteCount >= 2) {
        const uint16_t *chars = (const uint16_t *)utf16.bytes;
        if (chars[length - 1] == 0) {
            [utf16 setLength:byteCount - 2];
        }
    }

    return [[NSString alloc] initWithData:utf16 encoding:NSUTF16LittleEndianStringEncoding];
}

#pragma mark Layout

- (NSArray<FFXRegion *> *)regions
{
    if (!_valid) return @[];

    NSMutableArray<FFXRegion *> *result = [NSMutableArray array];
    mach_vm_address_t address = 0;
    natural_t depth = 0;

    while (YES) {
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
        mach_vm_size_t size = 0;
        mach_port_t objectName = MACH_PORT_NULL;

        kern_return_t kr = mach_vm_region_recurse(_port,
                                                  &address,
                                                  &size,
                                                  &depth,
                                                  (vm_region_recurse_info_t)&info,
                                                  &count);
        if (kr != KERN_SUCCESS) break;

        if (info.is_submap) {
            depth += 1;
            continue;
        }

        FFXRegion *region = [FFXRegion new];
        region.startAddress = address;
        region.endAddress = address + size;
        region.protection = info.protection;
        [result addObject:region];

        address += size;
        depth = 0;

        if (result.count > 100000) break;   // sanity ceiling
    }

    return result;
}

- (NSArray<FFXModule *> *)modules
{
    if (!_valid) return @[];

    struct task_dyld_info dyldInfo;
    mach_msg_type_number_t count = TASK_DYLD_INFO_COUNT;
    kern_return_t kr = task_info(_port, TASK_DYLD_INFO, (task_info_t)&dyldInfo, &count);
    if (kr != KERN_SUCCESS || dyldInfo.all_image_info_addr == 0) return @[];

    uint64_t allImages = dyldInfo.all_image_info_addr;
    uint32_t imageCount = [self readU32:allImages + 0x04];
    uint64_t infoArray = [self readU64:allImages + 0x08];
    if (imageCount == 0 || imageCount > 8192 || infoArray == 0) return @[];

    NSMutableArray<FFXModule *> *result = [NSMutableArray arrayWithCapacity:imageCount];

    // dyld_image_info: imageLoadAddress, imageFilePath, imageFileModDate (3 x 8 bytes).
    for (uint32_t i = 0; i < imageCount; i++) {
        uint64_t entry = infoArray + (uint64_t)i * 24;
        uint64_t loadAddress = [self readU64:entry];
        uint64_t pathPointer = [self readU64:entry + 8];
        if (loadAddress == 0 || pathPointer == 0) continue;

        NSString *path = [self readCString:pathPointer maxLength:1024];
        if (path.length == 0) continue;

        FFXModule *module = [FFXModule new];
        module.loadAddress = loadAddress;
        module.path = path;
        module.name = path.lastPathComponent;
        module.size = [self imageSizeAtLoadAddress:loadAddress];
        [result addObject:module];
    }

    [result sortUsingComparator:^NSComparisonResult(FFXModule *a, FFXModule *b) {
        if (a.loadAddress < b.loadAddress) return NSOrderedAscending;
        if (a.loadAddress > b.loadAddress) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    // Fill in any image whose header could not be parsed with the gap to
    // its neighbour, so `containsAddress:` stays sane.
    for (NSUInteger i = 0; i < result.count; i++) {
        FFXModule *module = result[i];
        if (module.size != 0) continue;
        uint64_t next = (i + 1 < result.count) ? result[i + 1].loadAddress : 0;
        module.size = next > module.loadAddress ? (next - module.loadAddress) : 0x4000000ULL;
    }

    return result;
}

/// Walks the Mach-O load commands and returns the span the image occupies
/// in the target's address space. 0 when the header cannot be parsed.
- (uint64_t)imageSizeAtLoadAddress:(uint64_t)base
{
    uint32_t magic = [self readU32:base];
    if (magic != 0xfeedfacf) return 0;      // MH_MAGIC_64

    uint32_t ncmds = [self readU32:base + 16];
    if (ncmds == 0 || ncmds > 4096) return 0;

    uint64_t cursor = base + 32;            // sizeof(mach_header_64)
    uint64_t highest = base;

    for (uint32_t i = 0; i < ncmds; i++) {
        uint32_t cmd = [self readU32:cursor];
        uint32_t cmdsize = [self readU32:cursor + 4];
        if (cmdsize < 8 || cmdsize > 0x10000) break;

        if (cmd == kFFXLCSeGment64) {
            uint64_t vmaddr = [self readU64:cursor + 24];
            uint64_t vmsize = [self readU64:cursor + 32];
            if (vmaddr + vmsize > highest) highest = vmaddr + vmsize;
        }

        cursor += cmdsize;
    }

    return highest > base ? (highest - base) : 0;
}

- (uint64_t)baseAddressOfModuleNamed:(NSString *)name
{
    if (name.length == 0) return 0;

    NSString *needle = name.lowercaseString;
    for (FFXModule *module in [self modules]) {
        NSString *candidate = module.name.lowercaseString;
        if ([candidate isEqualToString:needle]) return module.loadAddress;
        if ([[candidate stringByDeletingPathExtension] isEqualToString:[needle stringByDeletingPathExtension]]) {
            return module.loadAddress;
        }
    }
    return 0;
}

#pragma mark Scanning

- (uint64_t)findPattern:(NSData *)pattern
                   mask:(nullable NSString *)mask
                inRange:(FFXAddressRange)range
{
    if (!_valid || pattern.length == 0 || range.end <= range.start) return 0;

    const size_t patternLength = pattern.length;
    const uint8_t *patternBytes = pattern.bytes;

    // Normalised mask: 1 = must match, 0 = wildcard.
    uint8_t *maskBytes = calloc(patternLength, 1);
    if (!maskBytes) return 0;
    for (size_t i = 0; i < patternLength; i++) {
        if (mask == nil || i >= mask.length) {
            maskBytes[i] = 1;
        } else {
            unichar c = [mask characterAtIndex:i];
            maskBytes[i] = (c == 'x' || c == 'X') ? 1 : 0;
        }
    }

    const size_t chunkSize = 4 * 1024 * 1024;
    const size_t overlap = patternLength > 1 ? patternLength - 1 : 0;
    uint8_t *buffer = malloc(chunkSize + overlap);
    if (!buffer) { free(maskBytes); return 0; }

    uint64_t found = 0;
    uint64_t cursor = range.start;

    while (cursor < range.end) {
        size_t want = (size_t)MIN((uint64_t)(chunkSize + overlap), range.end - cursor);
        if (![self read:cursor into:buffer length:want]) break;

        size_t limit = want >= patternLength ? want - patternLength + 1 : 0;
        for (size_t offset = 0; offset < limit; offset++) {
            if (maskBytes[0] && buffer[offset] != patternBytes[0]) continue;

            BOOL matched = YES;
            for (size_t k = 1; k < patternLength; k++) {
                if (maskBytes[k] && buffer[offset + k] != patternBytes[k]) {
                    matched = NO;
                    break;
                }
            }
            if (matched) {
                found = cursor + offset;
                goto done;
            }
        }

        if (want <= overlap) break;
        cursor += (want - overlap);
    }

done:
    free(buffer);
    free(maskBytes);
    return found;
}

- (uint64_t)findPatternAnywhere:(NSData *)pattern mask:(nullable NSString *)mask
{
    for (FFXRegion *region in [self regions]) {
        if (!region.isReadable || region.length < pattern.length) continue;
        uint64_t hit = [self findPattern:pattern
                                    mask:mask
                                 inRange:FFXMakeRange(region.startAddress, region.length)];
        if (hit) return hit;
    }
    return 0;
}

@end
