#include <stdlib.h>
#include "trap_code.h"
#include "memory_ops.h"

// Store and JIT calls are thread-confined. Registration and withdrawal run
// outside guest execution. The fault handler only reads immutable range pairs.
typedef struct jit_trap_code {
    struct jit_trap_code *next;
    struct jit_trap_code **link;
    jit_callable_registry_t *registry;
    void *context; // Retained managed JIT context.
    int64_t *ranges;
    void *symbols;
    uintptr_t entry_start;
    uint32_t entry_size;
    int64_t *reachable; // This registration's id followed by its transitive direct imports.
} jit_trap_code_t;

// Direct imports can link independently installed modules on this thread.
static _Thread_local jit_trap_code_t *thread_code;
static _Thread_local uint64_t next_code_id;

MOONBIT_FFI_EXPORT void wasmoon_unregister_trap_code(void *object) {
    jit_trap_code_t *code = object;
    if (!code->link) return;
    *code->link = code->next;
    if (code->next) code->next->link = code->link;
    code->link = NULL;
    code->next = NULL;
}

static void release_trap_code(void *object) {
    jit_trap_code_t *code = object;
    wasmoon_unregister_trap_code(code);
    if (code->symbols) moonbit_decref(code->symbols);
    if (code->reachable) moonbit_decref(code->reachable);
    if (code->context) moonbit_decref(code->context);
    moonbit_decref(code->ranges);
    if (code->registry) moonbit_decref(code->registry);
}

MOONBIT_FFI_EXPORT void *wasmoon_register_trap_code(
    void *context, jit_callable_registry_t *registry, int64_t *ranges
) {
    jit_trap_code_t *code = moonbit_make_external_object(release_trap_code, sizeof(*code));
    jit_trap_code_t **head = registry ? &registry->trap_code : &thread_code;
    if (registry) moonbit_incref(registry);
    if (context) moonbit_incref(context);
    *code = (jit_trap_code_t){
        .registry = registry, .ranges = ranges,
        .context = context,
        .next = *head, .link = head
    };
    if (code->next) code->next->link = &code->next;
    *head = code;
    return code;
}

MOONBIT_FFI_EXPORT int64_t *wasmoon_imported_code_ids(int64_t entry) {
    for (jit_trap_code_t *code = thread_code; code; code = code->next) {
        if ((uintptr_t)entry - code->entry_start < code->entry_size) {
            moonbit_incref(code->reachable);
            return code->reachable;
        }
    }
    return moonbit_make_int64_array(0, 0);
}

MOONBIT_FFI_EXPORT void *wasmoon_register_linked_code(
    void *context, int64_t *ranges, int64_t start, int32_t size, int64_t *reachable
) {
    if (size < 0 || !reachable || Moonbit_array_length(reachable) == 0) abort();
    jit_trap_code_t *code = wasmoon_register_trap_code(context, NULL, ranges);
    code->entry_start = (uintptr_t)start;
    code->entry_size = (uint32_t)size;
    reachable[0] = (int64_t)++next_code_id;
    code->reachable = reachable;
    return code;
}

MOONBIT_FFI_EXPORT void wasmoon_set_trap_symbols(jit_trap_code_t *code, void *symbols) {
    if (code->symbols) moonbit_decref(code->symbols);
    code->symbols = symbols;
}

// Publish a new immutable snapshot without replacing this registration's
// identity. Importers retain that identity across lazy compilation.
MOONBIT_FFI_EXPORT void wasmoon_set_trap_ranges(jit_trap_code_t *code, int64_t *ranges) {
    int64_t *old = code->ranges;
    code->ranges = ranges;
    moonbit_decref(old);
}

static int contains_pc(const int64_t *ranges, uintptr_t pc) {
    if (!ranges) return 0;
    int32_t count = Moonbit_array_length(ranges) / 2;
    if (!count || pc < (uintptr_t)ranges[0] || pc >= (uintptr_t)ranges[2 * count - 1]) return 0;
    int32_t lo = 0, hi = count;
    while (lo < hi) {
        int32_t mid = lo + (hi - lo) / 2;
        if (pc < (uintptr_t)ranges[2 * mid]) hi = mid;
        else if (pc >= (uintptr_t)ranges[2 * mid + 1]) lo = mid + 1;
        else return 1;
    }
    return 0;
}

MOONBIT_FFI_EXPORT void wasmoon_set_local_code_ranges(void *context, int64_t *ranges) {
    jit_context_t *ctx = (void *)(uintptr_t)wasmoon_jit_context_ptr(context);
    if (!ctx) { moonbit_decref(ranges); return; }
    if (ctx_runtime(ctx)->code_ranges) moonbit_decref(ctx_runtime(ctx)->code_ranges);
    ctx_runtime(ctx)->code_ranges = ranges;
}

static const jit_trap_code_t *linked_code_for(const jit_context_t *ctx) {
    for (const jit_trap_code_t *code = thread_code; code; code = code->next)
        if ((uintptr_t)wasmoon_jit_context_ptr(code->context) == (uintptr_t)ctx) return code;
    return NULL;
}

static int reachable_from(const jit_trap_code_t *root, const jit_trap_code_t *candidate) {
    if (!root) return 1; // Store registry already scopes its members.
    if (!root->reachable || !candidate->reachable) return 0;
    for (int i = 0; i < Moonbit_array_length(root->reachable); ++i)
        if (root->reachable[i] == candidate->reachable[0]) return 1;
    return 0;
}

static const jit_trap_code_t *find_owner(const jit_trap_code_t *head,
    const jit_trap_code_t *root, uintptr_t pc, const void *guard_fault) {
    for (const jit_trap_code_t *code = head; code; code = code->next) {
        if (!contains_pc(code->ranges, pc) || !reachable_from(root, code)) continue;
        if (guard_fault) {
            jit_context_t *owner = (void *)(uintptr_t)wasmoon_jit_context_ptr(code->context);
            if (!owner || !in_memory_guard(ctx_memory0(owner), (uintptr_t)guard_fault)) continue;
        }
        return code;
    }
    return NULL;
}

MOONBIT_FFI_EXPORT void *wasmoon_find_trap_symbols(jit_trap_code_t *code, int64_t pc) {
    if (!code->link) return NULL;
    const jit_trap_code_t *owner = code->registry ?
        find_owner(code->registry->trap_code, NULL, (uintptr_t)pc, NULL) :
        find_owner(thread_code, code, (uintptr_t)pc, NULL);
    if (!owner || !owner->symbols) return NULL;
    moonbit_incref(owner->symbols);
    return owner->symbols;
}

static int owns_fault(jit_context_t *ctx, uintptr_t pc, const void *guard_fault) {
    if (!ctx) return 0;
    if (contains_pc(ctx_runtime(ctx)->code_ranges, pc) &&
        (!guard_fault || in_memory_guard(ctx_memory0(ctx), (uintptr_t)guard_fault))) return 1;
    jit_callable_registry_t *registry = ctx_runtime(ctx)->callable_registry;
    if (registry && find_owner(registry->trap_code, NULL, pc, guard_fault)) return 1;
    const jit_trap_code_t *root = linked_code_for(ctx);
    return root && find_owner(thread_code, root, pc, guard_fault);
}

int is_memory_guard_page_access(jit_context_t *ctx, uintptr_t pc, void *addr) {
    return addr && owns_fault(ctx, pc, addr);
}

int jit_owns_pc(jit_context_t *ctx, uintptr_t pc) {
    return owns_fault(ctx, pc, NULL);
}
