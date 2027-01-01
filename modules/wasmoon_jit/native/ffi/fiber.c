#include "trap.h"
#include "fiber.h"
#include "hostcall.h"
#include "atomic_wait.h"
#include "fiber_sanitizer.h"
#include "trap_codes.h"
#include "fiber_protocol.h"
#include "native_alloc.h"
#include "ffi_callbacks.h"
#include <stdlib.h>
#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#endif

#ifndef _WIN32
#include <pthread.h>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#endif

#if defined(WASMOON_ADDRESS_SANITIZER)
#include <sanitizer/common_interface_defs.h>
#define WASMOON_NO_ADDRESS_SANITIZE __attribute__((no_sanitize("address")))
#else
#define WASMOON_NO_ADDRESS_SANITIZE
#endif

typedef int64_t (*native_fiber_entry_fn)(void *closure);

static WASMOON_NO_FUNCTION_SANITIZE int64_t call_native_fiber_entry(
    native_fiber_entry_fn entry,
    void *closure
) {
    return entry(closure);
}

#if defined(_WIN32)
typedef struct { void *handle; } native_fiber_context_t;
#elif defined(__x86_64__) || defined(_M_X64)
typedef struct {
    uintptr_t sp;
    uintptr_t rbx;
    uintptr_t rbp;
    uintptr_t r12;
    uintptr_t r13;
    uintptr_t r14;
    uintptr_t r15;
} native_fiber_context_t;
#elif defined(__aarch64__) || defined(_M_ARM64)
typedef struct {
    uintptr_t sp;
    uintptr_t x19;
    uintptr_t x20;
    uintptr_t x21;
    uintptr_t x22;
    uintptr_t x23;
    uintptr_t x24;
    uintptr_t x25;
    uintptr_t x26;
    uintptr_t x27;
    uintptr_t x28;
    uintptr_t x29;
    uintptr_t x30;
    uint64_t d8;
    uint64_t d9;
    uint64_t d10;
    uint64_t d11;
    uint64_t d12;
    uint64_t d13;
    uint64_t d14;
    uint64_t d15;
} native_fiber_context_t;
#else
#error "Wasmoon native fibers require x86_64 or AArch64"
#endif

typedef struct native_fiber {
    native_fiber_context_t context;
    native_fiber_context_t caller;
    uintptr_t caller_jit;
    struct native_fiber *resumer;
    int parked_jit;
    void *mapping;
    size_t mapping_size;
    size_t guard_size;
    size_t usable_size;
#ifndef _WIN32
    void *spare_child_mapping;
    size_t spare_child_mapping_size;
#endif
    native_fiber_entry_fn entry;
    void *closure;
    int owns_closure;
    int startup_failed;
#ifdef _WIN32
    DWORD owner_thread;
#else
    pthread_t owner_thread;
#endif
    wasmoon_fiber_state_code_t state;
    int64_t resume_value;
    int64_t yielded_value;
    int64_t return_value;
    jit_parked_activation_t parked;
    void *atomic_waiter;
    native_fiber_resource_t *resources;
    const void *caller_stack_bottom;
    size_t caller_stack_size;
} native_fiber_t;

// Shared with the native assembly and MilkIR StackSwitchCall emitters.
#ifndef _WIN32
_Static_assert(offsetof(native_fiber_t, context) == 0 &&
    offsetof(native_fiber_t, caller) == sizeof(native_fiber_context_t) &&
    offsetof(native_fiber_t, caller_jit) == 2 * sizeof(native_fiber_context_t),
    "guest switch needs adjacent saved and caller contexts");
#if defined(__aarch64__)
_Static_assert(sizeof(native_fiber_context_t) == 168 &&
    offsetof(native_fiber_context_t, x19) == 8 &&
    offsetof(native_fiber_context_t, x30) == 96 &&
    offsetof(native_fiber_context_t, d8) == 104, "AArch64 fiber context ABI");
#else
_Static_assert(sizeof(native_fiber_context_t) == 56 &&
    offsetof(native_fiber_context_t, rbx) == 8 &&
    offsetof(native_fiber_context_t, rbp) == 16 &&
    offsetof(native_fiber_context_t, r12) == 24, "x64 fiber context ABI");
#endif
#endif

typedef struct {
    native_fiber_t *fiber;
    void *jit_context;
    int64_t trampoline_ptr;
    int64_t func_ptr;
    int64_t *values;
    int values_len;
    int capture_exceptions;
    int64_t exception_ref;
    void *exception_roots;
} native_jit_continuation_t;

#ifndef _WIN32
extern void wasmoon_native_fiber_swap(
    native_fiber_context_t *from,
    const native_fiber_context_t *to
);
#else
static void wasmoon_native_fiber_swap(
    native_fiber_context_t *from, const native_fiber_context_t *to
) {
    // The outer advance acquires thread-fiber support before changing state.
    from->handle = GetCurrentFiber();
    SwitchToFiber(to->handle);
}
#endif




static _Thread_local native_fiber_t *current_native_fiber = NULL;

static int fiber_on_owner_thread(const native_fiber_t *fiber) {
#ifdef _WIN32
    return fiber && fiber->owner_thread == GetCurrentThreadId();
#else
    return fiber && pthread_equal(fiber->owner_thread, pthread_self());
#endif
}

static void native_fiber_swap_stacks(
    native_fiber_context_t *from,
    const native_fiber_context_t *to,
    const void *target_stack_bottom,
    size_t target_stack_size,
    int is_finishing,
    const void **old_stack_bottom,
    size_t *old_stack_size
) {
#if defined(WASMOON_SANITIZER_FIBER_HOOKS)
    if (wasmoon_address_sanitizer_active()) {
        void *fake_stack = NULL;
        wasmoon_sanitizer_start_switch_fiber(
            is_finishing ? NULL : &fake_stack, target_stack_bottom, target_stack_size
        );
        wasmoon_native_fiber_swap(from, to);
        wasmoon_sanitizer_finish_switch_fiber(fake_stack, old_stack_bottom, old_stack_size);
        return;
    }
#endif
    (void)target_stack_bottom;
    (void)target_stack_size;
    (void)is_finishing;
    (void)old_stack_bottom;
    (void)old_stack_size;
    wasmoon_native_fiber_swap(from, to);
}

static void release_fiber_resources(native_fiber_t *fiber) {
    while (fiber && fiber->resources) {
        native_fiber_resource_t *scope = fiber->resources;
        fiber->resources = scope->next;
        scope->owner = NULL;
        scope->release(scope->resource);
    }
}

void native_fiber_own_resource(native_fiber_resource_t *scope, void *resource, void (*release)(void *)) {
    if (!current_native_fiber) return;
    if (scope->owner) abort();
    *scope = (native_fiber_resource_t){current_native_fiber, current_native_fiber->resources, resource, release};
    current_native_fiber->resources = scope;
}

void native_fiber_disown_resource(native_fiber_resource_t *scope) {
    if (!scope->owner) return;
    native_fiber_resource_t **link = &scope->owner->resources;
    while (*link && *link != scope) link = &(*link)->next;
    if (*link != scope) abort();
    *link = scope->next;
    scope->owner = NULL;
}

#ifndef _WIN32
static void release_spare_child_stack(native_fiber_t *fiber) {
    if (!fiber->spare_child_mapping) return;
    munmap(fiber->spare_child_mapping, fiber->spare_child_mapping_size);
    fiber->spare_child_mapping = NULL;
    fiber->spare_child_mapping_size = 0;
}
#endif

static void release_fiber_stack(native_fiber_t *fiber) {
    release_fiber_resources(fiber);
    if (fiber && fiber->atomic_waiter) {
        wasmoon_atomic_wait_destroy(fiber->atomic_waiter);
        fiber->atomic_waiter = NULL;
    }
#ifdef _WIN32
    if (!fiber || !fiber->context.handle) return;
    DeleteFiber(fiber->context.handle);
#else
    if (!fiber) return;
    release_spare_child_stack(fiber);
    if (!fiber->mapping) return;
    munmap(fiber->mapping, fiber->mapping_size);
#endif
    fiber->mapping = NULL;
    fiber->mapping_size = 0;
    fiber->guard_size = 0;
    fiber->usable_size = 0;
    memset(&fiber->context, 0, sizeof(fiber->context));
}

#ifdef _WIN32
static VOID WINAPI fiber_bootstrap(void *unused) {
    (void)unused;
#else
static WASMOON_NO_ADDRESS_SANITIZE void fiber_bootstrap(void) {
#endif
    const void *caller_stack_bottom = NULL;
    size_t caller_stack_size = 0;
#if defined(WASMOON_SANITIZER_FIBER_HOOKS)
    if (wasmoon_address_sanitizer_active()) {
        wasmoon_sanitizer_finish_switch_fiber(NULL, &caller_stack_bottom, &caller_stack_size);
    }
#endif
    native_fiber_t *fiber = current_native_fiber;
    if (!fiber ||
        fiber->state != WASMOON_FIBER_STATE_RUNNING ||
        !fiber->entry) {
        abort();
    }
    fiber->caller_stack_bottom = caller_stack_bottom;
    fiber->caller_stack_size = caller_stack_size;
#ifdef _WIN32
    ULONG guarantee = 32768;
    NT_TIB *tib = (NT_TIB *)NtCurrentTeb();
    MEMORY_BASIC_INFORMATION region;
    if (!wasmoon_native_allocation_allowed() || !SetThreadStackGuarantee(&guarantee) ||
        !VirtualQuery(tib->StackLimit, &region, sizeof(region))) {
        fiber->startup_failed = 1;
    } else {
        fiber->mapping = region.AllocationBase;
        fiber->mapping_size = (uintptr_t)tib->StackBase - (uintptr_t)fiber->mapping;
        fiber->guard_size = (uintptr_t)tib->StackLimit - (uintptr_t)fiber->mapping;
        fiber->usable_size = (uintptr_t)tib->StackBase - (uintptr_t)tib->StackLimit;
    }
#endif
    if (!fiber->startup_failed)
        fiber->return_value = call_native_fiber_entry(fiber->entry, fiber->closure);
    release_fiber_resources(fiber);
    fiber->state = fiber->startup_failed ? WASMOON_FIBER_STATE_CANCELLED : WASMOON_FIBER_STATE_RETURNED;
    native_fiber_swap_stacks(
        &fiber->context,
        &fiber->caller,
        fiber->caller_stack_bottom,
        fiber->caller_stack_size,
        1,
        NULL,
        NULL
    );
    abort();
}

static int64_t native_jit_continuation_entry(void *closure);

static native_fiber_t *allocate_fiber(
    native_fiber_entry_fn entry,
    void *closure,
    int owns_closure,
    int64_t requested_stack_size
) {
    if (!entry || requested_stack_size <= 0) return NULL;
#ifdef _WIN32
    native_fiber_t *fiber = wasmoon_native_calloc(1, sizeof(*fiber));
    if (!fiber) return NULL;
    size_t size = (size_t)requested_stack_size;
    if (size < 65536) size = 65536;
    fiber->entry = entry;
    fiber->closure = closure;
    fiber->owns_closure = owns_closure;
    fiber->owner_thread = GetCurrentThreadId();
    fiber->state = WASMOON_FIBER_STATE_READY;
    fiber->usable_size = size;
    SYSTEM_INFO info;
    GetSystemInfo(&info);
    fiber->guard_size = info.dwPageSize;
    // Keep uncommitted space below the stack, including at exact MiB sizes.
    // Equal commit/reserve sizes can otherwise leave the allocation base writable.
    if (size > SIZE_MAX - info.dwAllocationGranularity) { free(fiber); return NULL; }
    size_t reserve = size + info.dwAllocationGranularity;
    fiber->context.handle = CreateFiberEx(size, reserve, FIBER_FLAG_FLOAT_SWITCH,
                                         fiber_bootstrap, NULL);
    if (!fiber->context.handle) { free(fiber); return NULL; }
    return fiber;
#else
    long page_value = sysconf(_SC_PAGESIZE);
    if (page_value <= 0) return NULL;
    size_t page_size = (size_t)page_value;
    size_t requested = (size_t)requested_stack_size;
    if (requested < 64 * 1024) requested = 64 * 1024;
    if (requested > SIZE_MAX - page_size) return NULL;
    size_t usable_size = (requested + page_size - 1) / page_size * page_size;
    size_t mapping_size = page_size + usable_size;
    native_fiber_t *parent = current_native_fiber;
    // Both C guest continuations and JIT entries use a guarded native stack.
    // Closure-backed host fibers own their stacks independently.
    int reuse = !owns_closure && parent &&
        parent->spare_child_mapping_size == mapping_size;
    void *mapping;
    if (reuse) {
        mapping = parent->spare_child_mapping;
    } else {
        mapping = mmap(NULL, mapping_size, PROT_READ | PROT_WRITE,
                       MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
        if (mapping == MAP_FAILED) return NULL;
        if (mprotect(mapping, page_size, PROT_NONE) != 0) {
            munmap(mapping, mapping_size);
            return NULL;
        }
    }

    native_fiber_t *fiber = (native_fiber_t *)wasmoon_native_calloc(1, sizeof(native_fiber_t));
    if (!fiber) {
        if (!reuse) munmap(mapping, mapping_size);
        return NULL;
    }
    if (reuse) {
        parent->spare_child_mapping = NULL;
        parent->spare_child_mapping_size = 0;
    }
    fiber->mapping = mapping;
    fiber->mapping_size = mapping_size;
    fiber->guard_size = page_size;
    fiber->usable_size = usable_size;
    fiber->entry = entry;
    fiber->closure = closure;
    fiber->owns_closure = owns_closure;
    fiber->owner_thread = pthread_self();
    fiber->state = WASMOON_FIBER_STATE_READY;

    uintptr_t stack_top = (uintptr_t)mapping + mapping_size;
#if defined(__x86_64__) || defined(_M_X64)
    stack_top &= ~(uintptr_t)0xF;
    stack_top -= sizeof(uintptr_t);
    *(uintptr_t *)stack_top = (uintptr_t)abort;
    stack_top -= sizeof(uintptr_t);
    *(uintptr_t *)stack_top = (uintptr_t)fiber_bootstrap;
    fiber->context.sp = stack_top;
#elif defined(__aarch64__) || defined(_M_ARM64)
    stack_top &= ~(uintptr_t)0xF;
    fiber->context.sp = stack_top;
    fiber->context.x30 = (uintptr_t)fiber_bootstrap;
#endif
    return fiber;
#endif
}

static void destroy_fiber(native_fiber_t *fiber) {
    if (!fiber) return;
    if (fiber->state == WASMOON_FIBER_STATE_RUNNING) return;
    jit_abandon_activation(&fiber->parked);
    release_fiber_stack(fiber);
    if (fiber->owns_closure && fiber->closure) {
        moonbit_decref(fiber->closure);
        fiber->closure = NULL;
    }
    free(fiber);
}

static void finalize_native_fiber(void *self) {
    native_fiber_t **slot = (native_fiber_t **)self;
    if (!slot || !*slot) return;
    destroy_fiber(*slot);
    *slot = NULL;
}

static native_fiber_t *managed_fiber_ptr(void *managed) {
    if (!managed) return NULL;
    return *(native_fiber_t **)managed;
}

static int64_t native_jit_continuation_entry(void *closure) {
    native_jit_continuation_t *continuation =
        (native_jit_continuation_t *)closure;
    if (continuation->capture_exceptions) {
        return wasmoon_jit_call_trampoline_captured(
            continuation->trampoline_ptr,
            wasmoon_jit_context_ptr(continuation->jit_context),
            continuation->func_ptr, continuation->values, continuation->values_len,
            &continuation->exception_ref, &continuation->exception_roots);
    }
    return wasmoon_jit_call_trampoline(
        continuation->trampoline_ptr,
        wasmoon_jit_context_ptr(continuation->jit_context),
        continuation->func_ptr,
        continuation->values,
        continuation->values_len
    );
}

static void finalize_native_jit_continuation(void *self) {
    native_jit_continuation_t *continuation =
        (native_jit_continuation_t *)self;
    destroy_fiber(continuation->fiber);
    continuation->fiber = NULL;
    gc_heap_unregister_parked_roots(continuation->exception_roots);
    continuation->exception_roots = NULL;
    continuation->exception_ref = 0;
    if (continuation->jit_context) {
        moonbit_decref(continuation->jit_context);
        continuation->jit_context = NULL;
    }
    if (continuation->values) {
        moonbit_decref(continuation->values);
        continuation->values = NULL;
    }
}

MOONBIT_FFI_EXPORT void *wasmoon_native_fiber_alloc(
    native_fiber_entry_fn entry,
    void *closure,
    int64_t stack_size
) {
    native_fiber_t *fiber = allocate_fiber(entry, closure, 1, stack_size);
    if (!fiber) {
        if (closure) moonbit_decref(closure);
        return NULL;
    }
    native_fiber_t **managed = (native_fiber_t **)moonbit_make_external_object(
        finalize_native_fiber,
        sizeof(native_fiber_t *)
    );
    if (!managed) {
        destroy_fiber(fiber);
        return NULL;
    }
    *managed = fiber;
    return managed;
}

MOONBIT_FFI_EXPORT void *wasmoon_native_jit_continuation_alloc(
    void *jit_context,
    int64_t trampoline_ptr,
    int64_t func_ptr,
    int64_t *values,
    int values_len,
    int64_t stack_size,
    int32_t capture_exceptions
) {
    native_jit_continuation_t *continuation =
        (native_jit_continuation_t *)moonbit_make_external_object(
            finalize_native_jit_continuation,
            sizeof(native_jit_continuation_t)
        );
    if (!continuation) {
        if (jit_context) moonbit_decref(jit_context);
        if (values) moonbit_decref(values);
        return NULL;
    }
    memset(continuation, 0, sizeof(*continuation));
    continuation->jit_context = jit_context;
    continuation->trampoline_ptr = trampoline_ptr;
    continuation->func_ptr = func_ptr;
    continuation->values = values;
    continuation->values_len = values_len;
    continuation->capture_exceptions = capture_exceptions;
    continuation->fiber = allocate_fiber(
        native_jit_continuation_entry,
        continuation,
        0,
        stack_size
    );
    if (!continuation->fiber) {
        finalize_native_jit_continuation(continuation);
        return NULL;
    }
    return continuation;
}

MOONBIT_FFI_EXPORT int64_t wasmoon_native_jit_exception_reference(void *managed) {
    native_jit_continuation_t *call = (native_jit_continuation_t *)managed;
    return call ? call->exception_ref : 0;
}

MOONBIT_FFI_EXPORT void wasmoon_native_jit_exception_close(void *managed) {
    native_jit_continuation_t *call = (native_jit_continuation_t *)managed;
    if (!call) return;
    gc_heap_unregister_parked_roots(call->exception_roots);
    call->exception_roots = NULL;
    call->exception_ref = 0;
}

MOONBIT_FFI_EXPORT int wasmoon_native_fiber_continue(
    void *managed,
    int64_t resume_value
) {
    native_fiber_t *fiber = managed_fiber_ptr(managed);
    if (!fiber) return WASMOON_FIBER_ADVANCE_INVALID_HANDLE;
    if (!fiber_on_owner_thread(fiber)) {
        return WASMOON_FIBER_ADVANCE_WRONG_THREAD;
    }
    if (fiber->state != WASMOON_FIBER_STATE_READY &&
        fiber->state != WASMOON_FIBER_STATE_SUSPENDED) {
        return WASMOON_FIBER_ADVANCE_INVALID_TRANSITION;
    }
#ifdef _WIN32
    int converted = !IsThreadAFiber();
    if (converted && (!wasmoon_native_allocation_allowed() ||
        !ConvertThreadToFiberEx(NULL, FIBER_FLAG_FLOAT_SWITCH)))
        return WASMOON_FIBER_ADVANCE_RESOURCE_FAILURE;
#endif
    native_fiber_t *previous = current_native_fiber;
#ifndef _WIN32
    int first_advance = fiber->state == WASMOON_FIBER_STATE_READY;
#endif
    current_native_fiber = fiber;
    fiber->caller_jit = 0;
    fiber->parked_jit = 0;
    fiber->resume_value = resume_value;
    fiber->state = WASMOON_FIBER_STATE_RUNNING;
    native_fiber_swap_stacks(
        &fiber->caller,
        &fiber->context,
        fiber->mapping ? (const unsigned char *)fiber->mapping + fiber->guard_size : NULL,
        fiber->usable_size,
        0,
        NULL,
        NULL
    );
    current_native_fiber = previous;
#ifdef _WIN32
    // Reversal on the same current thread cannot allocate or change fibers.
    if (converted && !ConvertFiberToThread()) abort();
#endif
    if (fiber->startup_failed) {
        release_fiber_stack(fiber);
        if (fiber->owns_closure && fiber->closure) moonbit_decref(fiber->closure);
        fiber->closure = NULL;
        return WASMOON_FIBER_ADVANCE_RESOURCE_FAILURE;
    }
    if (fiber->state == WASMOON_FIBER_STATE_SUSPENDED) {
        return WASMOON_FIBER_ADVANCE_SUSPENDED;
    }
    if (fiber->state == WASMOON_FIBER_STATE_RETURNED) {
#ifndef _WIN32
        // Only a successful, never-suspended native entry can donate a mapping.
        // Keep at most one equally sized stack, including the Component
        // runtime's 16 MiB stack, while the parent is running.
        if (first_advance && previous && !previous->spare_child_mapping &&
            !fiber->owns_closure &&
            fiber->return_value == 0 && fiber->usable_size == previous->usable_size &&
            fiber->usable_size <= 16 * 1024 * 1024 &&
            !fiber->parked.roots && !fiber->parked.activation &&
            !fiber->atomic_waiter && !fiber->resources) {
            previous->spare_child_mapping = fiber->mapping;
            previous->spare_child_mapping_size = fiber->mapping_size;
            fiber->mapping = NULL;
            fiber->mapping_size = 0;
        }
#endif
        return WASMOON_FIBER_ADVANCE_RETURNED;
    }
    return WASMOON_FIBER_ADVANCE_INVALID_STATE;
}

static int park_fiber(native_fiber_t *fiber, int64_t value) {
    if (!fiber || fiber->state != WASMOON_FIBER_STATE_RUNNING) {
        return 0;
    }
    fiber->yielded_value = value;
    fiber->state = WASMOON_FIBER_STATE_SUSPENDED;
    if (!jit_park_activation(&fiber->parked)) {
        fiber->state = WASMOON_FIBER_STATE_RUNNING;
        return 0;
    }
#ifndef _WIN32
    // A parked caller owns only the stack needed to resume it.
    release_spare_child_stack(fiber);
#endif
    return 1;
}

static int64_t unpark_fiber(native_fiber_t *fiber) {
    jit_resume_activation(&fiber->parked);
    if (fiber->state != WASMOON_FIBER_STATE_RUNNING) return INT64_MIN;
    return fiber->resume_value;
}

MOONBIT_FFI_EXPORT int64_t wasmoon_native_fiber_yield(int64_t value) {
    native_fiber_t *fiber = current_native_fiber;
    if (!park_fiber(fiber, value)) return INT64_MIN;
    native_fiber_swap_stacks(
        &fiber->context,
        &fiber->caller,
        fiber->caller_stack_bottom,
        fiber->caller_stack_size,
        0,
        &fiber->caller_stack_bottom,
        &fiber->caller_stack_size
    );
    return unpark_fiber(fiber);
}

int native_fiber_park_guest(int64_t event, void **pair) {
#ifndef _WIN32
    if (!wasmoon_address_sanitizer_active()) {
        native_fiber_t *fiber = current_native_fiber;
        if (!park_fiber(fiber, event)) return 0;
        fiber->parked_jit = 1;
        *pair = fiber;
        return 1;
    }
#endif
    // Windows owns its fiber stacks. ASan requires the paired start/finish
    // callbacks around the swap, including when only the executable uses ASan.
    *pair = NULL;
    return wasmoon_native_fiber_yield(event) != INT64_MIN;
}

// The compiler addresses the control block relative to caller_jit so the
// size of the target-specific machine contexts never enters shared IR.
#ifndef _WIN32
#define CONTROL_OFFSET(field, offset) _Static_assert(offsetof(native_fiber_t, field) == \
    offsetof(native_fiber_t, caller_jit) + offset, "stack switch offset: " #field)
CONTROL_OFFSET(resumer, 8);
CONTROL_OFFSET(parked_jit, 16);
CONTROL_OFFSET(spare_child_mapping, 56);
CONTROL_OFFSET(state, 104);
CONTROL_OFFSET(resume_value, 112);
CONTROL_OFFSET(parked, 136);
_Static_assert(offsetof(jit_parked_activation_t, activation) == 0, "parked activation pointer");
_Static_assert(WASMOON_FIBER_STATE_RUNNING == 1 && WASMOON_FIBER_STATE_SUSPENDED == 2 &&
    sizeof(wasmoon_fiber_state_code_t) == sizeof(int32_t), "inline fiber state");
#undef CONTROL_OFFSET
#endif

struct jit_parked_activation *native_fiber_switch_link(void *opaque, struct native_fiber *parent, native_switch_link_t *link) {
    native_fiber_t *fiber = opaque;
    if (!parent || current_native_fiber != fiber || !fiber->parked_jit ||
        !fiber->parked.activation) return NULL;
    *link = (native_switch_link_t){&fiber->caller_jit, &current_native_fiber,
        &parent->resources, fiber->parked.activation};
    return &fiber->parked;
}

// A newly created stack, a native yield and a forwarded effect all have
// a C return address. Only a parked JIT frame accepts the short transfer.
int native_fiber_enter_guest(void *opaque) {
    native_fiber_t *fiber = opaque;
    if (!fiber->parked_jit || fiber->state != WASMOON_FIBER_STATE_SUSPENDED ||
        !fiber_on_owner_thread(fiber)) return 0;
    fiber->parked_jit = 0;
    fiber->caller_jit = 1;
    fiber->resumer = current_native_fiber;
    current_native_fiber = fiber;
    fiber->resume_value = 0;
    fiber->state = WASMOON_FIBER_STATE_RUNNING;
    return 1;
}

int native_fiber_leave_guest(void *opaque) {
    native_fiber_t *fiber = opaque;
    if (current_native_fiber != fiber || !fiber->caller_jit) abort();
    current_native_fiber = fiber->resumer;
    fiber->resumer = NULL;
    fiber->caller_jit = 0;
    if (fiber->state == WASMOON_FIBER_STATE_SUSPENDED) return WASMOON_FIBER_ADVANCE_SUSPENDED;
    if (fiber->state == WASMOON_FIBER_STATE_RETURNED) return WASMOON_FIBER_ADVANCE_RETURNED;
    return WASMOON_FIBER_ADVANCE_INVALID_STATE;
}

int64_t native_fiber_unpark_guest(void) {
    return unpark_fiber(current_native_fiber);
}

MOONBIT_FFI_EXPORT int wasmoon_native_fiber_cancel(void *managed) {
    native_fiber_t *fiber = managed_fiber_ptr(managed);
    if (!fiber) return WASMOON_FIBER_CANCEL_INVALID_HANDLE;
    if (!fiber_on_owner_thread(fiber)) {
        return WASMOON_FIBER_CANCEL_WRONG_THREAD;
    }
    if (fiber->state != WASMOON_FIBER_STATE_READY &&
        fiber->state != WASMOON_FIBER_STATE_SUSPENDED) {
        return WASMOON_FIBER_CANCEL_INVALID_TRANSITION;
    }
    fiber->state = WASMOON_FIBER_STATE_CANCELLED;
    jit_abandon_activation(&fiber->parked);
    release_fiber_stack(fiber);
    if (fiber->owns_closure && fiber->closure) {
        moonbit_decref(fiber->closure);
        fiber->closure = NULL;
    }
    return WASMOON_FIBER_CANCEL_OK;
}

MOONBIT_FFI_EXPORT int64_t wasmoon_native_hostcall_suspend_event(void) {
    return WASMOON_FIBER_EVENT_HOSTCALL_SUSPENDED;
}

int wasmoon_native_fiber_own_waiter(void *waiter) {
    native_fiber_t *fiber = current_native_fiber;
    if (!fiber) return 0;
    if (fiber->atomic_waiter) abort();
    fiber->atomic_waiter = waiter;
    return 1;
}

void wasmoon_native_fiber_release_waiter(void) {
    native_fiber_t *fiber = current_native_fiber;
    if (!fiber) return;
    wasmoon_atomic_wait_destroy(fiber->atomic_waiter);
    fiber->atomic_waiter = NULL;
}

MOONBIT_FFI_EXPORT int wasmoon_native_fiber_state(void *managed) {
    native_fiber_t *fiber = managed_fiber_ptr(managed);
    return fiber ? (int)fiber->state : WASMOON_FIBER_STATE_INVALID;
}

MOONBIT_FFI_EXPORT int64_t wasmoon_native_fiber_yielded_value(void *managed) {
    native_fiber_t *fiber = managed_fiber_ptr(managed);
    return fiber ? fiber->yielded_value : 0;
}

MOONBIT_FFI_EXPORT int64_t wasmoon_native_fiber_return_value(void *managed) {
    native_fiber_t *fiber = managed_fiber_ptr(managed);
    return fiber ? fiber->return_value : 0;
}

MOONBIT_FFI_EXPORT int64_t wasmoon_native_fiber_stack_size(void *managed) {
    native_fiber_t *fiber = managed_fiber_ptr(managed);
    return fiber ? (int64_t)fiber->usable_size : 0;
}

MOONBIT_FFI_EXPORT int64_t wasmoon_native_fiber_guard_size(void *managed) {
    native_fiber_t *fiber = managed_fiber_ptr(managed);
    return fiber ? (int64_t)fiber->guard_size : 0;
}

int wasmoon_native_fiber_stack_bounds(
    uintptr_t *stack_base,
    uintptr_t *stack_top,
    uintptr_t *guard_base,
    size_t *guard_size
) {
    native_fiber_t *fiber = current_native_fiber;
    if (!fiber || !fiber->mapping) return 0;
    if (stack_base) {
        *stack_base = (uintptr_t)fiber->mapping + fiber->guard_size;
    }
    if (stack_top) {
        *stack_top = (uintptr_t)fiber->mapping + fiber->mapping_size;
    }
    if (guard_base) *guard_base = (uintptr_t)fiber->mapping;
    if (guard_size) *guard_size = fiber->guard_size;
    return 1;
}

// Native guest continuations use the same stack, trap and GC ownership
// machinery without constructing a MoonBit closure on a suspendable stack.
void *native_fiber_alloc_c(int64_t (*entry)(void *), void *closure, int64_t stack_size) {
    return allocate_fiber(entry, closure, 0, stack_size);
}
int native_fiber_continue_c(void *fiber, int64_t value) {
    return wasmoon_native_fiber_continue(&fiber, value);
}
void native_fiber_destroy_c(void *fiber) { destroy_fiber(fiber); }
void *native_fiber_gc_roots_c(void *fiber) {
    return fiber ? ((native_fiber_t *)fiber)->parked.roots : NULL;
}
int64_t native_fiber_result_c(void *fiber) { return ((native_fiber_t *)fiber)->return_value; }
int64_t native_fiber_event_c(void *fiber) { return ((native_fiber_t *)fiber)->yielded_value; }

int64_t native_fiber_stack_size_c(void) {
    return current_native_fiber ? (int64_t)current_native_fiber->usable_size : 1048576;
}
