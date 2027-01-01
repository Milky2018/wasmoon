#include "trap.h"
#include "fiber.h"
#include "hostcall.h"
#include "exception.h"
#include "continuation.h"
#include "callable_lookup.h"
#include "trap_codes.h"
#include "fiber_protocol.h"
#include "native_alloc.h"
#include "ffi_callbacks.h"
#include <string.h>
#include <stdlib.h>

// Typed continuations run only compiled guest code and C frames on fibers.
// Handles are one-shot generations. Reachable handles own paused stacks;
// active resumers own stacks through their cancellation scopes.
#define CONT_EVENT 6001
#define CONT_CONSUMED WASMOON_TRAP_CONTINUATION_CONSUMED
#define CONT_UNHANDLED WASMOON_TRAP_UNHANDLED_SUSPENSION

typedef struct native_continuation_body native_continuation_body_t;

typedef struct {
    int32_t switching;
    int32_t tag;
    const int64_t *values;
    int32_t count;
    native_continuation_body_t *target;
} continuation_effect_t;

struct native_continuation_body {
    continuation_storage_t *storage;
    native_fiber_resource_t ownership;
    int64_t reference;
    int32_t slot;
    int marked;
    jit_context_t *context;
    native_continuation_type_t *type;
    void *fiber;
    int64_t function;
    int64_t *values;
    int32_t bound;
    int64_t *input;
    int32_t input_count;
    int32_t input_capacity;
    int64_t input_exception;
    void *input_root_registration;
    int64_t *input_roots;
    int64_t *suspend_outputs;
    int32_t suspend_count;
    // Valid only during a direct resume. All borrowed areas belong to the
    // resumer's still-live frame, never to a temporary C helper frame.
    native_continuation_body_t *previous;
    jit_context_t *resumer_context;
    const int64_t *handlers;
    int32_t handler_count;
    int64_t *outputs;
    int64_t thrown_exception;
    void *root_registration;
    int64_t *roots;
    continuation_effect_t effect;
    wasmoon_quota_t *pending_quota;
    // Only the regular same-activation path can borrow these pointers. A
    // zero epoch disables inline resume. A managed advance always disarms it.
    uint64_t epoch;
    jit_execution_state_t *parent_execution;
    jit_execution_state_t *child_execution;
    native_switch_link_t link;
    jit_trap_activation_t **active_slot;
    native_continuation_body_t **guest_slot;
    jit_trap_activation_t *parent_activation;
    struct native_fiber *parent_fiber;
    int32_t *debug_slot;
    int32_t debug_unused;
    int32_t inline_active;
    int32_t matched;
    void **heap_slot;
    void *empty_heap;
    GcHeap *switch_heap;
};

// The managed state owns storage. Only creation needs the store's quota callback.
typedef struct native_continuation_arena {
    void *state;
    continuation_storage_t *storage;
    int64_t (*create)(void *, continuation_create_request_t *);
} native_continuation_arena_t;

static _Thread_local native_continuation_body_t *current_guest;

// Pin every field used by inline_continuation.mbt. Offsets from execution
// are independent of the platform's signal and jump-buffer layout.
#define SLOT(type, field, offset) _Static_assert(offsetof(type, field) == offset, "inline ABI: " #field)
#define BODY(field, offset) SLOT(native_continuation_body_t, field, offset)
BODY(storage, 0); BODY(ownership, 8); BODY(reference, 40); BODY(slot, 48); BODY(marked, 52);
BODY(context, 56); BODY(fiber, 72); BODY(input_count, 112); BODY(suspend_outputs, 144);
BODY(suspend_count, 152); BODY(previous, 160); BODY(resumer_context, 168);
BODY(handlers, 176); BODY(handler_count, 184); BODY(outputs, 192);
BODY(epoch, 264); BODY(parent_execution, 272); BODY(child_execution, 280);
BODY(link, 288); BODY(active_slot, 320); BODY(guest_slot, 328); BODY(parent_activation, 336);
BODY(parent_fiber, 344); BODY(debug_slot, 352); BODY(inline_active, 364); BODY(matched, 368);
BODY(heap_slot, 376); BODY(switch_heap, 392);
SLOT(native_fiber_resource_t, owner, 0); SLOT(native_fiber_resource_t, next, 8);
SLOT(native_switch_link_t, control, 0); SLOT(native_switch_link_t, current, 8);
SLOT(native_switch_link_t, resources, 16); SLOT(native_switch_link_t, child, 24);
SLOT(continuation_storage_t, bodies, 0); SLOT(continuation_storage_t, count, 8);
SLOT(continuation_storage_t, next_reference, 20); SLOT(continuation_storage_t, live, 24);
SLOT(native_continuation_arena_t, storage, 8);
SLOT(jit_execution_state_t, switch_body, 128); SLOT(jit_execution_state_t, switch_epoch, 136);
SLOT(jit_execution_state_t, poll_controls, 64);
SLOT(jit_execution_state_t, gc_function_frame_head, 104);
SLOT(jit_execution_state_t, gc_root_scope_head, 112);
SLOT(jit_execution_state_t, exception_ref, 16); SLOT(jit_execution_state_t, exception_value_count, 40);
SLOT(jit_execution_state_t, spilled_locals_count, 56); SLOT(jit_execution_state_t, gc_root_scratch_len, 88);
#define ACTIVATION(field, offset) SLOT(jit_trap_activation_t, field, offsetof(jit_trap_activation_t, execution) + offset)
ACTIVATION(debug_current_func_idx, 152); ACTIVATION(previous_debug_func_idx, 156);
ACTIVATION(context_detached, 160);
#define PREFIX(field, delta) SLOT(jit_runtime_state_t, field, sizeof(jit_runtime_state_t) - delta)
PREFIX(continuation_arena, 192); PREFIX(execution, 232);
PREFIX(callable_tags, 72); PREFIX(callable_tag_count, 12);
#undef PREFIX
#undef ACTIVATION
#undef BODY
#undef SLOT

#if defined(_MSC_VER) && !defined(__clang__)
__declspec(noreturn) static void continuation_trap(int code);
#else
static void continuation_trap(int code) __attribute__((noreturn));
#endif
static void continuation_trap(int code) {
    g_trap_code = code;
    siglongjmp(g_trap_jmp_buf, 1);
}

static void release_body(native_continuation_body_t *body) {
    native_fiber_disown_resource(&body->ownership);
    if (body->reference) {
        body->reference = 0;
        --body->storage->live;
    }
    void *fiber = body->fiber;
    body->fiber = NULL;
    // The owned registration can borrow the fiber's parked slot.
    gc_heap_unregister_parked_roots(body->root_registration);
    body->root_registration = NULL;
    body->roots = NULL;
    if (fiber) native_fiber_destroy_c(fiber);
    free(body->values);
    body->values = NULL;
    free(body->input);
    body->input = NULL;
    gc_heap_unregister_parked_roots(body->input_root_registration);
    body->input_root_registration = NULL;
    body->input_roots = NULL;
}

static void finalize_body(void *opaque) {
    native_continuation_body_t *body = opaque;
    release_body(body);
    if (body->pending_quota) {
        wasmoon_quota_release(body->pending_quota, 1);
        moonbit_decref(body->pending_quota);
    }
}

static void release_owned_body(void *opaque) {
    release_body(opaque);
}

static void pin_body(native_continuation_body_t *body) {
    native_fiber_own_resource(&body->ownership, body, release_owned_body);
}

static void clear_storage(continuation_storage_t *storage) {
    // A stack's cancellation scopes can pin another body in this table.
    // Close every physical resource before dropping any table-owned body.
    for (int32_t i = 0; i < storage->count; ++i)
        if (storage->bodies[i]) release_body(storage->bodies[i]);
    for (int32_t i = 0; i < storage->count; ++i)
        if (storage->bodies[i]) moonbit_decref(storage->bodies[i]);
    free(storage->bodies);
    storage->bodies = NULL;
    storage->count = storage->capacity = storage->first_free = storage->live = 0;
}

static void finalize_storage(void *opaque) { clear_storage(opaque); }

MOONBIT_FFI_EXPORT continuation_storage_t *wasmoon_continuation_storage_new(void) {
    continuation_storage_t *storage = moonbit_make_external_object(finalize_storage, sizeof(*storage));
    memset(storage, 0, sizeof(*storage));
    return storage;
}
MOONBIT_FFI_EXPORT void wasmoon_continuation_storage_clear(continuation_storage_t *storage) { clear_storage(storage); }
MOONBIT_FFI_EXPORT int32_t wasmoon_continuation_storage_count(continuation_storage_t *storage) { return storage->count; }
MOONBIT_FFI_EXPORT void wasmoon_continuation_storage_reclaim(continuation_storage_t *storage) {
    storage->first_free = storage->count;
    for (int32_t i = 0; i < storage->count; ++i) {
        native_continuation_body_t *body = storage->bodies[i];
        if (body && !body->values) {
            storage->bodies[i] = NULL;
            moonbit_decref(body);
        }
        if (!storage->bodies[i] && i < storage->first_free) storage->first_free = i;
    }
    while (storage->count && !storage->bodies[storage->count - 1]) --storage->count;
    if (!storage->count) {
        free(storage->bodies);
        storage->bodies = NULL;
        storage->capacity = 0;
    } else if (storage->count <= storage->capacity / 4) {
        void *bodies = realloc(storage->bodies, (size_t)storage->count * sizeof(*storage->bodies));
        if (bodies) { storage->bodies = bodies; storage->capacity = storage->count; }
    }
}
MOONBIT_FFI_EXPORT int32_t wasmoon_continuation_has_entries(continuation_storage_t *storage) {
    return storage->live != 0;
}
MOONBIT_FFI_EXPORT int64_t wasmoon_continuation_lookup(continuation_storage_t *storage, int64_t reference) {
    if (reference >= 0 || !(reference & 1)) return 0;
    uint32_t slot = (uint32_t)(~(uint64_t)reference >> 32);
    if (slot >= (uint32_t)storage->count) return 0;
    native_continuation_body_t *body = storage->bodies[slot];
    return body && body->reference == reference ? (int64_t)(uintptr_t)body : 0;
}
MOONBIT_FFI_EXPORT void wasmoon_continuation_body_close(int64_t address) { release_body((void *)(uintptr_t)address); }
static int body_on_heap(native_continuation_body_t *body, GcHeap *heap) {
    return gc_heap_registration_heap(body->root_registration) == heap ||
        gc_heap_registration_heap(body->input_root_registration) == heap ||
        gc_heap_registration_heap(native_fiber_gc_roots_c(body->fiber)) == heap;
}

void continuation_arena_release(native_continuation_arena_t *arena) { if (arena) moonbit_decref(arena); }

void continuation_types_free(jit_context_t *ctx) {
    native_continuation_type_t *type = ctx_runtime(ctx)->continuation_types;
    while (type) {
        native_continuation_type_t *next = type->next;
        free(type->roots);
        free(type);
        type = next;
    }
    ctx_runtime(ctx)->continuation_types = NULL;
}

static int32_t bind_body_roots(native_continuation_arena_t *arena, native_continuation_body_t *body) {
    void *registrations[] = { body->root_registration, body->input_root_registration,
        native_fiber_gc_roots_c(body->fiber) };
    for (size_t i = 0; i < sizeof(registrations) / sizeof(registrations[0]); ++i) {
        if (registrations[i]) {
            if (!gc_heap_bind_continuation_roots(registrations[i], arena, &body->reference))
                return 0;
        }
    }
    return 1;
}

void continuation_arena_mark(native_continuation_arena_t *arena, int64_t reference) {
    if (!arena) return;
    native_continuation_body_t *body = (void *)(uintptr_t)wasmoon_continuation_lookup(arena->storage, reference);
    if (body) body->marked = 1;
}
static int32_t marked_handles(native_continuation_arena_t *arena, int64_t *roots, int reset) {
    int32_t count = 0;
    if (!arena) return 0;
    continuation_storage_t *storage = arena->storage;
    for (int32_t i = 0; i < storage->count; ++i) {
        native_continuation_body_t *body = storage->bodies[i];
        if (body && body->reference && body->marked) {
            if (roots) roots[count] = body->reference;
            if (reset) body->marked = 0;
            ++count;
        }
    }
    return count;
}
int32_t continuation_arena_marked_count(native_continuation_arena_t *arena) {
    return marked_handles(arena, NULL, 0);
}
void continuation_arena_copy_marked(native_continuation_arena_t *arena, int64_t *roots) {
    marked_handles(arena, roots, 0);
}
void continuation_arena_reset_marks(native_continuation_arena_t *arena) {
    marked_handles(arena, NULL, 1);
}
void continuation_arena_sweep(native_continuation_arena_t *arena, GcHeap *heap) {
    if (!arena) return;
    continuation_storage_t *storage = arena->storage;
    for (int32_t i = 0; i < storage->count; ++i) {
        native_continuation_body_t *body = storage->bodies[i];
        if (body && body->reference && body_on_heap(body, heap)) {
            if (!body->marked) release_body(body);
            body->marked = 0;
        }
    }
    wasmoon_continuation_storage_reclaim(storage);
}

MOONBIT_FFI_EXPORT int64_t *wasmoon_continuation_body_gc_roots(int64_t address) {
    native_continuation_body_t *body = (void *)(uintptr_t)address;
    if (!body) return moonbit_make_int64_array(0, 0);
    void *registrations[] = { body->root_registration, body->input_root_registration,
        native_fiber_gc_roots_c(body->fiber) };
    int64_t count = body->input_exception ? 1 : 0;
    for (size_t i = 0; i < sizeof(registrations) / sizeof(registrations[0]); ++i) {
        int32_t size = gc_heap_registered_root_count(registrations[i]);
        if (size < 0 || count + size > INT32_MAX) return moonbit_make_int64_array(1, -2);
        count += size;
    }
    int64_t *roots = moonbit_make_int64_array((int32_t)count, 0);
    int32_t at = 0;
    if (body->input_exception) roots[at++] = body->input_exception;
    for (size_t i = 0; i < sizeof(registrations) / sizeof(registrations[0]); ++i) {
        int32_t size = gc_heap_registered_root_count(registrations[i]);
        if (size < 0 || at + (int64_t)size > count ||
            gc_heap_copy_registered_roots(registrations[i], roots + at) != size) {
            moonbit_decref(roots);
            return moonbit_make_int64_array(1, -2);
        }
        at += size;
    }
    return roots;
}
// Negative odd words retain the native reference tag. The high 31 bits of
// the payload select the slot, and the low 31 bits never repeat in a store.
static int64_t publish_handle(native_continuation_arena_t *arena, native_continuation_body_t *body) {
    continuation_storage_t *storage = body->storage;
    if (!arena || arena->storage != storage || !body->values || body->reference) return 8;
    if (storage->next_reference == INT32_MAX) return 9;
    int64_t reference = -1 - ((int64_t)body->slot << 32) - ((int64_t)storage->next_reference << 1);
    if ((body->root_registration || body->input_root_registration || body->fiber) &&
        !bind_body_roots(arena, body)) return 8;
    ++storage->next_reference;
    ++storage->live;
    body->marked = 0;
    body->reference = reference;
    return reference;
}

static int64_t publish_continuation(native_continuation_arena_t *arena, native_continuation_body_t *body) {
    int64_t reference = publish_handle(arena, body);
    if (reference >= 0) { release_body(body); continuation_trap((int)reference); }
    native_fiber_disown_resource(&body->ownership);
    return reference;
}

static native_continuation_body_t *take_continuation(jit_context_t *ctx, int64_t reference) {
    native_continuation_arena_t *arena = ctx_runtime(ctx)->continuation_arena;
    if (!reference) continuation_trap(14);
    if (!arena) continuation_trap(CONT_CONSUMED);
    native_continuation_body_t *body = (void *)(uintptr_t)wasmoon_continuation_lookup(arena->storage, reference);
    if (!body) continuation_trap(CONT_CONSUMED);
    body->reference = 0;
    --arena->storage->live;
    if (!bind_body_roots(arena, body)) { release_body(body); continuation_trap(8); }
    return body;
}

static int32_t global_tag(jit_context_t *ctx, int32_t tag) {
    return tag >= 0 && tag < ctx_runtime(ctx)->callable_tag_count ? ctx_runtime(ctx)->callable_tags[tag] : tag;
}

static int bind_values(native_continuation_body_t *body, const int64_t *values, int32_t count) {
    if (count < 0 || count > body->type->params || body->bound > body->type->params - count) return 8;
    if (count) memcpy(body->values + body->bound, values, (size_t)count * sizeof(int64_t));
    if (body->roots) {
        for (int i = 0; i < count; ++i) {
            int slot = body->bound + i;
            body->roots[slot] = body->type->roots[slot] ? values[i] : 0;
        }
    }
    body->bound += count;
    return 0;
}

static int64_t continuation_entry(void *closure) {
    native_continuation_body_t *body = closure;
    int slots = body->type->params + body->type->results;
    return wasmoon_jit_call_trampoline_caught(body->type->trampoline,
        (int64_t)body->context, body->function, body->values, slots, &body->thrown_exception);
}

MOONBIT_FFI_EXPORT int64_t wasmoon_continuation_storage_create(continuation_storage_t *storage,
    continuation_create_request_t *request, wasmoon_quota_t *quota) {
    int32_t slot = storage->first_free;
    while (slot < storage->count && storage->bodies[slot]) ++slot;
    if (slot == storage->capacity) {
        size_t capacity = storage->capacity ? (size_t)storage->capacity * 2 : 16;
        if (capacity > INT32_MAX || capacity > SIZE_MAX / sizeof(*storage->bodies)) return 0;
        void *bodies = wasmoon_native_realloc(storage->bodies, capacity * sizeof(*storage->bodies));
        if (!bodies) return 0;
        storage->bodies = bodies;
        storage->capacity = (int32_t)capacity;
    }
    native_continuation_body_t *body = moonbit_make_external_object(finalize_body, sizeof(*body));
    memset(body, 0, sizeof(*body));
    body->storage = storage;
    body->slot = slot;
    body->context = request->context;
    body->type = request->type;
    body->function = request->function & ~(INT64_C(1) << 61);
    int slots = body->type->params + body->type->results;
    body->values = wasmoon_native_calloc(slots ? slots : 1, sizeof(int64_t));
    if (!body->values) { moonbit_decref(body); return 0; }
    GcHeap *heap = ctx_gc_heap(request->context);
    if (heap) {
        int32_t roots = body->type->params ? body->type->params : 1;
        if (!gc_heap_register_parked_roots(heap, roots, &body->root_registration, &body->roots)) {
            moonbit_decref(body); return 0;
        }
        memset(body->roots, 0, (size_t)roots * sizeof(int64_t));
    }
    if (quota) moonbit_incref(quota);
    body->pending_quota = quota;
    storage->bodies[slot] = body;
    storage->first_free = slot + 1;
    if (slot == storage->count) ++storage->count;
    int64_t reference = publish_handle(ctx_runtime(request->context)->continuation_arena, body);
    if (reference >= 0) {
        release_body(body);
        wasmoon_continuation_storage_reclaim(storage);
    }
    return reference;
}

static WASMOON_NO_FUNCTION_SANITIZE int64_t WASMOON_GUEST_ABI continuation_new(jit_context_t *ctx, int32_t index, int64_t function) {
    if (!function) continuation_trap(14);
    native_continuation_type_t *type = ctx_runtime(ctx)->continuation_types;
    while (type && type->index != index) type = type->next;
    native_continuation_arena_t *arena = ctx_runtime(ctx)->continuation_arena;
    if (!type || !arena) continuation_trap(8);
    continuation_create_request_t request = {ctx, type, callable_entry(ctx, function)};
    int64_t result = arena->create(arena->state, &request);
    if (result >= 0) continuation_trap(result ? (int)result : 9);
    return result;
}

// Bound arguments precede resume arguments. Only the prefix up to input_count
// is valid. Reference roots are held by a separate registration.
static int append_input(native_continuation_body_t *body, const int64_t *values,
    int32_t count, const int64_t *switched) {
    if (count < 0 || body->input_count > INT32_MAX - count - (switched != NULL)) return 8;
    int32_t total = body->input_count + count + (switched != NULL);
    if (total > body->input_capacity) {
        int64_t *input = wasmoon_native_realloc(body->input, (size_t)total * sizeof(*input));
        if (!input) return 9;
        body->input = input;
        body->input_capacity = total;
    }
    if (count) memcpy(body->input + body->input_count, values, (size_t)count * sizeof(*values));
    if (switched) body->input[total - 1] = *switched;
    body->input_count = total;
    return 0;
}

static int64_t WASMOON_GUEST_ABI continuation_bind(jit_context_t *ctx, int32_t input_type, int64_t reference,
    const int64_t *values, int32_t count) {
    native_continuation_body_t *body = take_continuation(ctx, reference);
    body->epoch = 0; // Binding can install a new input root registration.
    int code = 8;
    if (body->fiber) {
        native_continuation_type_t *type = ctx_runtime(ctx)->continuation_types;
        while (type && type->index != input_type) type = type->next;
        if (!type || count < 0 || count > type->params || body->input_count > INT32_MAX - count) goto failed;
        void *registration = NULL;
        int64_t *roots = NULL;
        int total = body->input_count + count;
        if (total && ctx_gc_heap(ctx)) {
            if (!gc_heap_register_parked_roots(ctx_gc_heap(ctx), total, &registration, &roots)) {
                code = 9; goto failed;
            }
            for (int i = 0; i < body->input_count; ++i)
                roots[i] = body->input_roots ? body->input_roots[i] : 0;
            for (int i = 0; i < count; ++i)
                roots[body->input_count + i] = type->roots[i] ? values[i] : 0;
        }
        gc_heap_unregister_parked_roots(body->input_root_registration);
        body->input_root_registration = registration;
        body->input_roots = roots;
        code = append_input(body, values, count, NULL);
        if (code) goto failed;
    } else {
        code = bind_values(body, values, count);
        if (code) goto failed;
    }
    return publish_continuation(ctx_runtime(ctx)->continuation_arena, body);
failed:
    release_body(body);
    continuation_trap(code);
}

static void clear_input(native_continuation_body_t *body) {
    body->input_count = 0;
    body->input_exception = 0;
    if (body->input_root_registration)
        gc_heap_unregister_parked_roots(body->input_root_registration);
    body->input_root_registration = NULL;
    body->input_roots = NULL;
}

static void deliver_input(native_continuation_body_t *body, int64_t *outputs, int32_t count) {
    int64_t exception = body->input_exception;
    if (!exception && count != body->input_count) continuation_trap(8);
    if (!exception && count) memcpy(outputs, body->input, (size_t)count * sizeof(int64_t));
    clear_input(body);
    if (exception) exception_throw_ref_impl(body->context, exception);
}

static void cache_switch_link(native_continuation_body_t *body, void *pair) {
    body->epoch = 0;
    jit_context_t *ctx = body->context;
    if (pair != body->fiber || body->input_root_registration) return;
    jit_parked_activation_t *parked = native_fiber_switch_link(pair, body->ownership.owner, &body->link);
    GcHeap *heap = ctx_gc_heap(ctx);
    if (!parked || gc_heap_registration_heap(body->root_registration) != heap ||
        gc_heap_registration_heap(parked->roots) != heap) return;
    jit_trap_activation_t *child = body->link.child;
    jit_trap_activation_t *parent = wasmoon_jit_activation_slot.current;
    if (!parent || child->previous != parent || child->context != ctx || parent->context != ctx ||
        !child->inherit_controls || child->controls != parent->controls ||
        child->previous_execution != &parent->execution || ctx_runtime(ctx)->execution != &parent->execution)
        return;
    // The body stays registered until release. The GC follows the parked
    // slot only while the child is detached, including before publication.
    if (heap) jit_share_parked_roots(parked, body->root_registration);
    body->switch_heap = heap;
    body->parent_execution = &parent->execution;
    body->child_execution = &child->execution;
    body->active_slot = &wasmoon_jit_activation_slot.current;
    body->guest_slot = &current_guest;
    body->parent_activation = parent;
    body->parent_fiber = body->ownership.owner;
    body->debug_slot = ctx_debug_current_func_idx_address(ctx);
    if (!body->debug_slot) body->debug_slot = &body->debug_unused;
    body->heap_slot = ctx_gc_heap_address(ctx);
    if (!body->heap_slot) body->heap_slot = &body->empty_heap;
    // Publication consumes the next generation. It cannot repeat during the
    // lifetime of the store, even if a later invocation reuses this stack.
    if (!parent->execution.switch_epoch)
        parent->execution.switch_epoch = (uint64_t)body->storage->next_reference + 1;
    body->epoch = parent->execution.switch_epoch;
}

static void *park_effect(int64_t *outputs, int32_t output_count) {
    void *pair;
    if (!native_fiber_park_guest(CONT_EVENT, &pair)) continuation_trap(9);
    if (pair) {
        // The generated caller's output area lives on the parked guest stack.
        current_guest->suspend_outputs = outputs;
        current_guest->suspend_count = output_count;
        cache_switch_link(current_guest, pair);
    } else {
        deliver_input(current_guest, outputs, output_count);
    }
    return pair;
}

static void WASMOON_GUEST_ABI continuation_finish(void) {
    // The first direct resume may land at a previously managed suspension.
    if (current_guest->inline_active) return;
    if (native_fiber_unpark_guest() == INT64_MIN) continuation_trap(9);
    native_continuation_body_t *body = current_guest;
    int64_t *outputs = body->suspend_outputs;
    body->suspend_outputs = NULL;
    deliver_input(body, outputs, body->suspend_count);
}

static void * WASMOON_GUEST_ABI continuation_suspend(jit_context_t *ctx, int32_t tag,
    const int64_t *values, int32_t count, int64_t *outputs, int32_t output_count) {
    if (!current_guest) continuation_trap(CONT_UNHANDLED);
    current_guest->effect = (continuation_effect_t){0, global_tag(ctx, tag), values, count, NULL};
    return park_effect(outputs, output_count);
}

static void * WASMOON_GUEST_ABI continuation_switch(jit_context_t *ctx, int32_t tag, int64_t reference,
    const int64_t *values, int32_t count, int64_t *outputs, int32_t output_count) {
    native_continuation_body_t *target = take_continuation(ctx, reference);
    if (!current_guest) { release_body(target); continuation_trap(CONT_UNHANDLED); }
    pin_body(target);
    current_guest->effect = (continuation_effect_t){1, global_tag(ctx, tag), values, count, target};
    return park_effect(outputs, output_count);
}

static int prepare_resume(native_continuation_body_t *body,
    const int64_t *values, int32_t count, int64_t exception, const int64_t *switched) {
    body->epoch = 0;
    body->inline_active = 0;
    if (!body->fiber) {
        int code = bind_values(body, values, count);
        if (!code && switched) code = bind_values(body, switched, 1);
        if (code) return code;
        if (body->bound != body->type->params && !exception) return 8;
        body->fiber = native_fiber_alloc_c(continuation_entry, body, native_fiber_stack_size_c());
        if (!body->fiber) return 9;
    } else {
        int code = append_input(body, values, count, switched);
        if (code) return code;
    }
    body->input_exception = exception;
    return 0;
}

static int32_t drive_resume(native_continuation_body_t *body, jit_context_t *ctx,
    const int64_t *handlers, int32_t handler_count, int64_t *outputs, int status);

// A pointer enters the child directly. An odd result encodes the completed
// handler index (including -1 on normal return) for a native advance.
static uintptr_t WASMOON_GUEST_ABI continuation_resume(jit_context_t *ctx, int64_t reference,
    const int64_t *values, int32_t count, const int64_t *handlers, int32_t handler_count,
    int64_t *outputs, int32_t exception_tag) {
    native_continuation_body_t *body = take_continuation(ctx, reference);
    pin_body(body);
    int prepare_error = 0;
    int64_t exception = 0;
    if (exception_tag == -1) {
        if (count != 1) prepare_error = 8;
        else { exception = values[0]; if (!exception) prepare_error = 14; }
    } else if (exception_tag >= 0) {
        exception = exception_try_capture_payload(ctx, exception_tag, values, count);
        if (exception <= 0) prepare_error = exception ? (int)-exception : 9;
    }
    if (prepare_error) { release_body(body); continuation_trap(prepare_error); }
    if (!body->fiber && exception) {
        release_body(body);
        exception_throw_ref_impl(ctx, exception);
    }
    prepare_error = prepare_resume(body, values, exception ? 0 : count, exception, NULL);
    if (prepare_error) { release_body(body); continuation_trap(prepare_error); }
    if (native_fiber_enter_guest(body->fiber)) {
        body->previous = current_guest;
        body->resumer_context = ctx;
        body->handlers = handlers;
        body->handler_count = handler_count;
        body->outputs = outputs;
        current_guest = body;
        return (uintptr_t)body->fiber;
    }
    int32_t result = drive_resume(body, ctx, handlers, handler_count, outputs, -1);
    return ((uintptr_t)(uint32_t)result << 1) | 1;
}

static int32_t WASMOON_GUEST_ABI continuation_resume_finish(void) {
    native_continuation_body_t *body = current_guest;
    body->inline_active = 0;
    int status = native_fiber_leave_guest(body->fiber);
    current_guest = body->previous;
    return drive_resume(body, body->resumer_context, body->handlers, body->handler_count, body->outputs, status);
}

static int32_t drive_resume(native_continuation_body_t *body, jit_context_t *ctx,
    const int64_t *handlers, int32_t handler_count, int64_t *outputs, int status) {
    int64_t resume_value = 0;
    int prepare_error;
    for (;;) {
        if (status == -1) {
            native_continuation_body_t *previous = current_guest;
            current_guest = body;
            status = native_fiber_continue_c(body->fiber, resume_value);
            current_guest = previous;
            resume_value = 0;
        }
        if (status == WASMOON_FIBER_ADVANCE_RETURNED) {
            int code = (int)native_fiber_result_c(body->fiber);
            int64_t thrown = body->thrown_exception;
            if (!code && body->type->results)
                memcpy(outputs, body->values + body->type->params, (size_t)body->type->results * sizeof(int64_t));
            release_body(body);
            if (code == 12 && thrown) exception_throw_ref_impl(ctx, thrown);
            if (code) continuation_trap(code);
            return -1;
        }
        if (status != WASMOON_FIBER_ADVANCE_SUSPENDED) {
            release_body(body);
            continuation_trap(status == WASMOON_FIBER_ADVANCE_RESOURCE_FAILURE
                ? WASMOON_TRAP_OUT_OF_MEMORY : WASMOON_TRAP_BACKEND);
        }
        status = -1;
        int64_t event = native_fiber_event_c(body->fiber);
        if (event != CONT_EVENT) {
            resume_value = wasmoon_native_fiber_yield(event);
            if (resume_value == INT64_MIN) continuation_trap(8);
            continue;
        }
        continuation_effect_t effect = body->effect;
        int matched = -1;
        for (int i = 0; i < handler_count; ++i) {
            if (global_tag(ctx, (int32_t)handlers[i * 3]) == effect.tag &&
                handlers[i * 3 + 1] == effect.switching) { matched = i; break; }
        }
        if (matched >= 0) {
            int64_t saved = publish_continuation(ctx_runtime(ctx)->continuation_arena, body);
            if (!effect.switching) {
                int64_t *region = outputs + handlers[matched * 3 + 2];
                if (effect.count) memcpy(region, effect.values, (size_t)effect.count * sizeof(int64_t));
                region[effect.count] = saved;
                return matched;
            }
            // The published source keeps the argument area alive until the
            // target has copied it. The saved handle is the final parameter.
            body = effect.target;
            native_fiber_disown_resource(&body->ownership);
            pin_body(body);
            prepare_error = prepare_resume(body, effect.values, effect.count, 0, &saved);
            if (prepare_error) { release_body(body); continuation_trap(prepare_error); }
            continue;
        }
        if (!current_guest) continuation_trap(CONT_UNHANDLED);
        current_guest->effect = effect;
        if (wasmoon_native_fiber_yield(CONT_EVENT) == INT64_MIN) continuation_trap(9);
        prepare_error = prepare_resume(body, current_guest->input, current_guest->input_count,
            current_guest->input_exception, NULL);
        clear_input(current_guest);
        if (prepare_error) { release_body(body); continuation_trap(prepare_error); }
    }
}

static void finalize_continuation_arena(void *opaque) {
    native_continuation_arena_t *arena = opaque;
    if (arena->state) moonbit_decref(arena->state);
}
MOONBIT_FFI_EXPORT native_continuation_arena_t *wasmoon_continuation_arena_new(
    void *state, continuation_storage_t *storage, int64_t (*create)(void *, continuation_create_request_t *)) {
    native_continuation_arena_t *arena = moonbit_make_external_object(finalize_continuation_arena, sizeof(*arena));
    moonbit_incref(state);
    *arena = (native_continuation_arena_t){state, storage, create};
    return arena;
}
MOONBIT_FFI_EXPORT int32_t wasmoon_continuation_arena_is_available(native_continuation_arena_t *arena) {
    return arena && arena->create;
}
MOONBIT_FFI_EXPORT void wasmoon_continuation_arena_bind(void *context, native_continuation_arena_t *arena) {
    jit_context_t *ctx = (jit_context_t *)wasmoon_jit_context_ptr(context);
    if (ctx && arena != ctx_runtime(ctx)->continuation_arena) {
        if (arena) moonbit_incref(arena);
        continuation_arena_release(ctx_runtime(ctx)->continuation_arena);
        ctx_runtime(ctx)->continuation_arena = arena;
    }
}
MOONBIT_FFI_EXPORT int32_t wasmoon_continuation_arena_is_bound(void *context) {
    jit_context_t *ctx = (jit_context_t *)wasmoon_jit_context_ptr(context);
    return ctx && ctx_runtime(ctx)->continuation_arena != NULL;
}
MOONBIT_FFI_EXPORT int32_t wasmoon_continuation_define_type(void *context, int32_t index,
    int64_t trampoline, int32_t params, int32_t results, const int32_t *roots) {
    jit_context_t *ctx = (jit_context_t *)wasmoon_jit_context_ptr(context);
    if (!ctx || params < 0 || results < 0 || !ctx_runtime(ctx)->continuation_arena) return 0;
    native_continuation_type_t *type = wasmoon_native_calloc(1, sizeof(*type));
    if (!type) return 0;
    type->index = index;
    type->params = params;
    type->results = results;
    type->trampoline = trampoline;
    if (params) {
        type->roots = wasmoon_native_malloc((size_t)params * sizeof(int32_t));
        if (!type->roots) { free(type); return 0; }
        memcpy(type->roots, roots, (size_t)params * sizeof(int32_t));
    }
    type->next = ctx_runtime(ctx)->continuation_types;
    ctx_runtime(ctx)->continuation_types = type;
    return 1;
}
MOONBIT_FFI_EXPORT int64_t wasmoon_cont_new_ptr(void) { return WASMOON_GUEST_ADDRESS(continuation_new); }
MOONBIT_FFI_EXPORT int64_t wasmoon_cont_bind_ptr(void) { return WASMOON_GUEST_ADDRESS(continuation_bind); }
MOONBIT_FFI_EXPORT int64_t wasmoon_cont_suspend_ptr(void) { return WASMOON_GUEST_ADDRESS(continuation_suspend); }
// Only POSIX direct transfers enter this zero-argument continuation.
MOONBIT_FFI_EXPORT int64_t wasmoon_cont_finish_ptr(void) { return (int64_t)(uintptr_t)continuation_finish; }
MOONBIT_FFI_EXPORT int64_t wasmoon_cont_resume_finish_ptr(void) { return (int64_t)(uintptr_t)continuation_resume_finish; }
MOONBIT_FFI_EXPORT int64_t wasmoon_cont_resume_ptr(void) { return WASMOON_GUEST_ADDRESS(continuation_resume); }
MOONBIT_FFI_EXPORT int64_t wasmoon_cont_switch_ptr(void) { return WASMOON_GUEST_ADDRESS(continuation_switch); }

#if defined(_MSC_VER) && !defined(__clang__)
WASMOON_DEFINE_GUEST_TARGET(continuation_bind);
WASMOON_DEFINE_GUEST_TARGET(continuation_new);
WASMOON_DEFINE_GUEST_TARGET(continuation_resume);
WASMOON_DEFINE_GUEST_TARGET(continuation_suspend);
WASMOON_DEFINE_GUEST_TARGET(continuation_switch);
#endif

// Publication owns private native body/request layouts; keep its test seam in
// this translation unit rather than duplicating those layouts in a fixture.
