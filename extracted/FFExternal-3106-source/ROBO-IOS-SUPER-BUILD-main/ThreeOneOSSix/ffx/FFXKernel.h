//
//  FFXKernel.h
//  3106 — FF External
//
//  Kernel bring-up for the FF external. Wraps the project's existing
//  kexploit / sandbox_escape chain into one idempotent entry point and
//  hands back a Mach task port for the game process.
//
//  This is the only file in the module that touches kernel memory
//  directly. Everything above it (FFXTask, FFXWorld, …) works through a
//  task port, so the rest of the module stays portable to a jailbroken
//  build where task_for_pid is granted by entitlement instead.
//

#import <Foundation/Foundation.h>
#import <mach/mach.h>

NS_ASSUME_NONNULL_BEGIN

/// Bring-up state of the kernel chain.
typedef NS_ENUM(NSInteger, FFXKernelState) {
    /// Nothing attempted yet.
    FFXKernelStateIdle = 0,
    /// The running iOS build has no supported kernel chain.
    FFXKernelStateUnsupported,
    /// A bring-up is in flight (the chain is not reentrant).
    FFXKernelStateBooting,
    /// Kernel R/W + root credentials are available.
    FFXKernelStateReady,
    /// Bring-up ran and failed; `lastError` says why.
    FFXKernelStateFailed,
};

/// Outcome of a single bring-up attempt.
typedef NS_ENUM(NSInteger, FFXKernelResult) {
    FFXKernelResultOK = 0,
    FFXKernelResultUnsupported,
    FFXKernelResultExploitFailed,
    FFXKernelResultSandboxEscapeFailed,
    FFXKernelResultAlreadyBooting,
};

@interface FFXKernel : NSObject

+ (instancetype)sharedKernel;

@property (nonatomic, readonly) FFXKernelState state;
/// Human-readable failure cause. Only meaningful once `state` is
/// `FFXKernelStateFailed`.
@property (nonatomic, copy, readonly, nullable) NSString *lastError;

/// True when the running iOS version can use the kernel backend at all.
/// This is the cheap check the UI should use to decide whether to show
/// the feature or the "unsupported" banner.
@property (class, nonatomic, readonly) BOOL isPlatformSupported;

/// Runs the kernel chain. **Blocking** — call it on a background queue.
/// Idempotent: a second call after success returns immediately.
- (FFXKernelResult)bringUp;

/// Drops the kernel R/W handle and restores process credentials.
/// Safe to call at any time; the next `bringUp` boots again.
- (void)tearDown;

/// True when the chain is up and kernel reads are known to work.
- (BOOL)isReady;

#pragma mark - Process lookup

/// All PIDs whose executable name matches one of `names`, in list order.
/// Only usable after `bringUp` — before that it returns an empty array.
- (NSArray<NSNumber *> *)processIDsMatchingNames:(NSArray<NSString *> *)names;

/// Kernel address of `struct proc` for `pid`, or 0 when not found.
- (uint64_t)procAddressForPID:(int)pid;

/// Mach task port for `pid`. The caller owns the send right.
/// The target's `CS_GET_TASK_ALLOW` flag is patched in and restored
/// around the call, so the game's own tamper checks see an unchanged
/// `cs_flags` on the next poll.
- (mach_port_t)taskPortForPID:(int)pid error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
