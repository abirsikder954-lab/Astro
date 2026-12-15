//
//  FFXKernel.m
//  3106 — FF External
//

#import "FFXKernel.h"

#import "../kexploit/kexploit_opa334.h"
#import "../kexploit/sandbox_escape.h"
#import "../kexploit/kutils.h"
#import "../kexploit/krw.h"
#import "../kexploit/offsets.h"

#import <sys/utsname.h>
#import <mach/mach.h>
#import <os/lock.h>

// Kernel-side globals owned by kexploit_opa334.m.
extern uint64_t g_kernel_base;

// Private libsystem entry points. Declared here instead of importing a
// private SDK header so the module still builds against the public SDK.
extern int csops(pid_t pid, unsigned int ops, void *useraddr, size_t usersize);
extern kern_return_t task_for_pid(mach_port_t target_tport, int pid, mach_port_t *t);

static const unsigned int kFFXCSOpsStatus = 0;          // CS_OPS_STATUS
static const uint32_t kFFXCSGetTaskAllow = 0x00000004;  // CS_GET_TASK_ALLOW

/// Highest supported major.minor for the kernel chain, mirroring
/// `ExploitSupportPolicy.supportsKernelExploit`. Kept as a C constant so
/// bring-up can refuse before touching the kernel.
static BOOL FFXVersionSupportsKernelChain(void)
{
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    if (v.majorVersion == 17) return YES;
    if (v.majorVersion == 18) return v.minorVersion <= 7;   // 18.0 – 18.7.x
    return NO;
}

@interface FFXKernel ()
@property (nonatomic, readwrite) FFXKernelState state;
@property (nonatomic, copy, readwrite, nullable) NSString *lastError;
@end

@implementation FFXKernel {
    os_unfair_lock _lock;
    uint64_t _selfProc;
    BOOL _kernelRWUp;
    /// Offset of `proc->p_csflags`, resolved once per boot.
    uint32_t _csFlagsOffset;
}

+ (instancetype)sharedKernel
{
    static FFXKernel *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [FFXKernel new]; });
    return shared;
}

+ (BOOL)isPlatformSupported
{
    return FFXVersionSupportsKernelChain();
}

- (instancetype)init
{
    if ((self = [super init])) {
        _lock = OS_UNFAIR_LOCK_INIT;
        _state = FFXKernelStateIdle;
        _csFlagsOffset = 0;
    }
    return self;
}

#pragma mark - Bring-up

- (FFXKernelResult)bringUp
{
    os_unfair_lock_lock(&_lock);
    if (_kernelRWUp && self.state == FFXKernelStateReady) {
        os_unfair_lock_unlock(&_lock);
        return FFXKernelResultOK;
    }
    if (self.state == FFXKernelStateBooting) {
        os_unfair_lock_unlock(&_lock);
        return FFXKernelResultAlreadyBooting;
    }
    self.state = FFXKernelStateBooting;
    os_unfair_lock_unlock(&_lock);

    FFXKernelResult result = [self runChain];

    os_unfair_lock_lock(&_lock);
    if (result == FFXKernelResultOK) {
        _kernelRWUp = YES;
        self.state = FFXKernelStateReady;
        self.lastError = nil;
    } else {
        _kernelRWUp = NO;
        self.state = (result == FFXKernelResultUnsupported)
            ? FFXKernelStateUnsupported
            : FFXKernelStateFailed;
    }
    os_unfair_lock_unlock(&_lock);

    return result;
}

- (FFXKernelResult)runChain
{
    if (!FFXVersionSupportsKernelChain()) {
        self.lastError = @"This iOS version has no kernel backend; "
                         @"the FF external needs iOS 17.0 – 18.7.x.";
        return FFXKernelResultUnsupported;
    }

    // Stage 1 — kernel read/write. The chain is not reentrant: if the
    // host app already ran it (the Unlock screen does this at launch),
    // `g_kernel_base` is non-zero and running it again would double-free
    // the exploit's kernel allocations.
    BOOL alreadyBooted = (g_kernel_base != 0);
    if (!alreadyBooted) {
        int kret = kexploit_opa334();
        if (kret != 0) {
            self.lastError = [NSString stringWithFormat:@"kernel chain failed (%d)", kret];
            return FFXKernelResultExploitFailed;
        }
    }

    _selfProc = proc_self();
    if (_selfProc == 0 || _selfProc == (uint64_t)-1) {
        self.lastError = @"kernel chain returned no self proc";
        return FFXKernelResultExploitFailed;
    }

    // Stage 2 — sandbox escape. Without this the task port is denied
    // long before the kernel is asked for it.
    if (!sandbox_access_is_active()) {
        int sret = sandbox_escape(_selfProc);
        if (sret != 0) {
            self.lastError = [NSString stringWithFormat:@"sandbox escape failed (%d)", sret];
            return FFXKernelResultSandboxEscapeFailed;
        }
    }

    // Stage 3 — root credentials. `task_for_pid` on another app is
    // gated on uid 0 even when the sandbox is out of the way.
    (void)sandbox_elevate_to_root(_selfProc);

    // Stage 4 — resolve `proc->p_csflags` now that R/W is up. This is
    // what lets us mint a task port for a non-debuggable app.
    _csFlagsOffset = [self resolveCSFlagsOffset];

    return FFXKernelResultOK;
}

- (void)tearDown
{
    os_unfair_lock_lock(&_lock);
    _kernelRWUp = NO;
    _selfProc = 0;
    _csFlagsOffset = 0;
    self.state = FFXKernelStateIdle;
    self.lastError = nil;
    os_unfair_lock_unlock(&_lock);
}

- (BOOL)isReady
{
    os_unfair_lock_lock(&_lock);
    BOOL ready = _kernelRWUp && self.state == FFXKernelStateReady;
    os_unfair_lock_unlock(&_lock);
    return ready;
}

#pragma mark - cs_flags discovery

/// `p_csflags` has no stable offset across kernel builds, so it is
/// discovered at runtime: our own status flags are known from `csops`,
/// and the candidate is validated against the same field read out of a
/// second process whose flags we can also query.
- (uint32_t)resolveCSFlagsOffset
{
    uint64_t proc = _selfProc;
    if (!proc) return 0;

    uint32_t selfFlags = 0;
    if (csops(getpid(), kFFXCSOpsStatus, &selfFlags, sizeof(selfFlags)) != 0) {
        return 0;
    }

    // A second, unrelated process to cross-check the candidate against.
    pid_t otherPID = 1;                       // launchd
    uint64_t otherProc = proc_find(1);
    uint32_t otherFlags = 0;
    if (!otherProc || otherProc == (uint64_t)-1 ||
        csops(otherPID, kFFXCSOpsStatus, &otherFlags, sizeof(otherFlags)) != 0) {
        otherProc = 0;
    }

    // `struct proc` is well under 0x1000 bytes on every shipped kernel;
    // scan a little past that to stay safe on future layouts.
    for (uint32_t off = 0x40; off < 0x1400; off += 4) {
        uint32_t candidate = 0;
        kreadbuf(proc + off, &candidate, sizeof(candidate));
        if (candidate != selfFlags) continue;

        // `p_flag` sits immediately before `p_csflags` in XNU. Reject
        // candidates whose neighbour carries bits outside the defined
        // P_* mask — that filters out floats, pointers and counters.
        uint32_t neighbour = 0;
        kreadbuf(proc + off - 4, &neighbour, sizeof(neighbour));
        if (neighbour & 0xFF800000) continue;

        if (otherProc) {
            uint32_t mirrored = 0;
            kreadbuf(otherProc + off, &mirrored, sizeof(mirrored));
            if (mirrored != otherFlags) continue;
        }

        return off;
    }

    return 0;
}

#pragma mark - Process lookup

- (NSArray<NSNumber *> *)processIDsMatchingNames:(NSArray<NSString *> *)names
{
    if (![self isReady] || names.count == 0) return @[];

    NSMutableArray<NSNumber *> *result = [NSMutableArray array];
    uint64_t start = _selfProc ?: proc_self();
    if (!start) return result;

    // Walk the all-process list in both directions; the list is circular
    // so we stop when we come back around. The cap guards against a
    // corrupted link turning this into an infinite loop.
    const NSUInteger cap = 4096;

    uint64_t proc = start;
    for (NSUInteger i = 0; i < cap; i++) {
        [self collectPIDFromProc:proc into:result names:names];
        uint64_t next = kread64(proc + off_proc_p_list_le_next);
        if (!next || next == start || next == (uint64_t)-1) break;
        proc = next;
    }

    proc = kread64(start + off_proc_p_list_le_prev);
    for (NSUInteger i = 0; i < cap && proc && proc != start && proc != (uint64_t)-1; i++) {
        [self collectPIDFromProc:proc into:result names:names];
        proc = kread64(proc + off_proc_p_list_le_prev);
    }

    return result;
}

- (void)collectPIDFromProc:(uint64_t)proc
                      into:(NSMutableArray<NSNumber *> *)result
                     names:(NSArray<NSString *> *)names
{
    if (!proc || proc == (uint64_t)-1) return;

    char name[32] = {0};
    kreadbuf(proc + off_proc_p_name, name, sizeof(name) - 1);
    if (name[0] == '\0') return;

    NSString *procName = [NSString stringWithUTF8String:name];
    if (!procName) return;

    for (NSString *wanted in names) {
        if ([procName isEqualToString:wanted]) {
            uint32_t pid = kread32(proc + off_proc_p_pid);
            if (pid != 0 && ![result containsObject:@(pid)]) {
                [result addObject:@(pid)];
            }
            return;
        }
    }
}

- (uint64_t)procAddressForPID:(int)pid
{
    if (![self isReady]) return 0;
    uint64_t proc = proc_find(pid);
    return (proc == (uint64_t)-1) ? 0 : proc;
}

#pragma mark - Task port

- (mach_port_t)taskPortForPID:(int)pid error:(NSError **)error
{
    if (![self isReady]) {
        if (error) {
            *error = [NSError errorWithDomain:@"FFXKernel"
                                         code:FFXKernelResultExploitFailed
                                     userInfo:@{NSLocalizedDescriptionKey: @"Kernel R/W is not up."}];
        }
        return MACH_PORT_NULL;
    }

    uint64_t proc = [self procAddressForPID:pid];
    if (!proc) {
        if (error) {
            *error = [NSError errorWithDomain:@"FFXKernel"
                                         code:-1
                                     userInfo:@{NSLocalizedDescriptionKey: @"Process not found."}];
        }
        return MACH_PORT_NULL;
    }

    // Patch CS_GET_TASK_ALLOW in, take the port, then put the flag back
    // exactly as it was. The window is a few instructions wide, so the
    // game's own periodic csops() polling does not observe it.
    uint32_t saved = 0;
    BOOL patched = NO;
    if (_csFlagsOffset) {
        kreadbuf(proc + _csFlagsOffset, &saved, sizeof(saved));
        kwrite32(proc + _csFlagsOffset, saved | kFFXCSGetTaskAllow);
        patched = YES;
    }

    mach_port_t port = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), pid, &port);

    if (patched) {
        kwrite32(proc + _csFlagsOffset, saved);
    }

    if (kr != KERN_SUCCESS || port == MACH_PORT_NULL) {
        if (error) {
            *error = [NSError errorWithDomain:@"FFXKernel"
                                         code:kr
                                     userInfo:@{NSLocalizedDescriptionKey:
                                        [NSString stringWithFormat:@"task_for_pid failed (0x%x).", kr]}];
        }
        return MACH_PORT_NULL;
    }

    return port;
}

@end
