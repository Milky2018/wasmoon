#include "../control/trap.h"
#include "../control/hostcall.h"
#include "../control/trap_codes.h"
#include <stdlib.h>

#ifdef __APPLE__
#include <pthread.h>
typedef struct {
    pthread_mutex_t lock;
    pthread_cond_t condition;
    int phase;
    int blocked;
} signal_mask_probe_t;

static void *signal_mask_worker(void *data) {
    signal_mask_probe_t *probe = data;
    sigset_t mask;
    sigemptyset(&mask);
    sigaddset(&mask, SIGUSR2);
    pthread_sigmask(SIG_BLOCK, &mask, NULL);
    pthread_mutex_lock(&probe->lock);
    probe->phase = 1;
    pthread_cond_signal(&probe->condition);
    while (probe->phase != 2) pthread_cond_wait(&probe->condition, &probe->lock);
    pthread_sigmask(SIG_SETMASK, NULL, &mask);
    probe->blocked = sigismember(&mask, SIGUSR2);
    pthread_mutex_unlock(&probe->lock);
    return NULL;
}

// Define the entry once, independently of inlining and function cloning.
#if defined(__aarch64__)
__asm__(".text\n.p2align 2\n.globl _wasmoon_mask_probe_break\n_wasmoon_mask_probe_break: brk #4\nret");
#else
__asm__(".text\n.globl _wasmoon_mask_probe_break\n_wasmoon_mask_probe_break: int3\n.short 4\nret");
#endif
extern void wasmoon_mask_probe_break(void);

static int WASMOON_GUEST_ABI signal_mask_trampoline(
    jit_context_t *ctx, int64_t *values, void *mode
) {
    (void)values;
    if ((uintptr_t)mode == 3) {
        int inner = wasmoon_jit_call_trampoline_caught(
            (int64_t)(uintptr_t)signal_mask_trampoline, (int64_t)(uintptr_t)ctx,
            2, NULL, 0, NULL);
        if (inner != 6) return -1;
        // Recovering the inner signal must leave the outer jump target active.
        g_trap_code = 6;
        siglongjmp(g_trap_jmp_buf, 1);
    }
    if ((uintptr_t)mode == 1) {
        g_trap_code = 6;
        siglongjmp(g_trap_jmp_buf, 1);
    }
    wasmoon_mask_probe_break();
    return -1;
}
#endif

MOONBIT_FFI_EXPORT int wasmoon_test_trap_signal_masks(void) {
#ifdef __APPLE__
    signal_mask_probe_t probe = {
        PTHREAD_MUTEX_INITIALIZER, PTHREAD_COND_INITIALIZER, 0, 0
    };
    sigset_t original, mask;
    pthread_sigmask(SIG_SETMASK, NULL, &original);
    sigemptyset(&mask);
    sigaddset(&mask, SIGUSR2);
    pthread_sigmask(SIG_UNBLOCK, &mask, NULL);
    pthread_sigmask(SIG_SETMASK, NULL, &mask);
    pthread_t worker;
    if (pthread_create(&worker, NULL, signal_mask_worker, &probe) != 0) abort();
    pthread_mutex_lock(&probe.lock);
    while (probe.phase != 1) pthread_cond_wait(&probe.condition, &probe.lock);
    jit_context_t *ctx = alloc_context_internal(0);
    if (!ctx) abort();
    ctx_runtime(ctx)->code_ranges = moonbit_make_int64_array(2, 0);
    ctx_runtime(ctx)->code_ranges[0] = (uintptr_t)wasmoon_mask_probe_break;
    ctx_runtime(ctx)->code_ranges[1] = (uintptr_t)wasmoon_mask_probe_break + 4;
    install_trap_handler();
    stack_t before, after;
    sigaltstack(NULL, &before);
    int passed = 1;
    for (int i = 0; i < 48; ++i) {
        int mode = i % 3 + 1;
        int result = wasmoon_jit_call_trampoline_caught(
            (int64_t)(uintptr_t)signal_mask_trampoline, (int64_t)(uintptr_t)ctx,
            mode, NULL, 0, NULL);
        passed &= result == 6;
        sigset_t current;
        pthread_sigmask(SIG_SETMASK, NULL, &current);
        passed &= current == mask;
        sigaltstack(NULL, &after);
        passed &= before.ss_sp == after.ss_sp && before.ss_size == after.ss_size &&
            before.ss_flags == after.ss_flags;
    }
    free_context_internal(ctx);
    probe.phase = 2;
    pthread_cond_signal(&probe.condition);
    pthread_mutex_unlock(&probe.lock);
    pthread_join(worker, NULL);
    passed &= probe.blocked;
    pthread_cond_destroy(&probe.condition);
    pthread_mutex_destroy(&probe.lock);
    pthread_sigmask(SIG_SETMASK, &original, NULL);
    return passed;
#else
    return 1;
#endif
}

// This low-level inactive contract has no public MoonBit entry point. Active
// bounds/type failures are exercised through public JIT/interpreter controls.
MOONBIT_FFI_EXPORT int wasmoon_test_inactive_trap_result(void) {
    if (g_trap_active) return 0;
    int saved_code = g_trap_code;
    const int codes[] = {
        WASMOON_TRAP_TABLE_BOUNDS, WASMOON_TRAP_UNINITIALIZED_ELEMENT,
        WASMOON_TRAP_INDIRECT_TYPE, WASMOON_TRAP_NULL_REFERENCE,
        WASMOON_TRAP_BACKEND
    };
    int passed = 1;
    for (size_t i = 0; i < sizeof(codes) / sizeof(codes[0]); ++i) {
        int64_t result = jit_trap_result(codes[i]);
        if (result != 0 || g_trap_code != codes[i] || g_trap_active) {
            passed = 0;
            break;
        }
    }
    g_trap_code = saved_code;
    g_trap_active = 0;
    return passed;
}


#ifndef _WIN32
static volatile sig_atomic_t forwarded_traps;

static void host_trap_handler(int sig, siginfo_t *info, void *context) {
    if (sig == SIGTRAP && info && context) ++forwarded_traps;
}

static int WASMOON_GUEST_ABI raise_host_signal(jit_context_t *ctx, int64_t *values, void *data) {
    (void)ctx; (void)values; (void)data;
    raise(SIGTRAP);
    return 0;
}
#endif

// This test runs in a dedicated package process, before its first guest call.
MOONBIT_FFI_EXPORT int wasmoon_test_chain_host_trap(void) {
#ifndef _WIN32
    struct sigaction host = {0}, saved;
    host.sa_sigaction = host_trap_handler;
    host.sa_flags = SA_SIGINFO;
    sigemptyset(&host.sa_mask);
    if (sigaction(SIGTRAP, &host, &saved) != 0) return 0;
    jit_context_t *ctx = alloc_context_internal(0);
    if (!ctx) abort();
    int result = wasmoon_jit_call_trampoline_caught(
        (int64_t)(uintptr_t)raise_host_signal, (int64_t)(uintptr_t)ctx, 1, NULL, 0, NULL);
    raise(SIGTRAP);
    free_context_internal(ctx);
    sigaction(SIGTRAP, &saved, NULL);
    return result == 0 && forwarded_traps == 2;
#else
    return 1;
#endif
}
