#include "trap_code.h"
#include "../memory/memory_ops.h"

// Store and JIT calls are thread-confined. Registration and withdrawal run
// outside guest execution. The fault handler only reads immutable range pairs.
typedef struct jit_trap_code {
    struct jit_trap_code *next;
    struct jit_trap_code **link;
    jit_callable_registry_t *registry;
    void *context; // Retained managed JIT context.
    int64_t *ranges;
    void *symbols;
} jit_trap_code_t;

static void release_trap_code(void *object) {
    jit_trap_code_t *code = object;
    *code->link = code->next;
    if (code->next) code->next->link = code->link;
    if (code->symbols) moonbit_decref(code->symbols);
    moonbit_decref(code->context);
    moonbit_decref(code->ranges);
    moonbit_decref(code->registry);
}

MOONBIT_FFI_EXPORT void *wasmoon_register_trap_code(
    void *context, jit_callable_registry_t *registry, int64_t *ranges
) {
    jit_trap_code_t *code = moonbit_make_external_object(release_trap_code, sizeof(*code));
    moonbit_incref(registry);
    moonbit_incref(context);
    *code = (jit_trap_code_t){
        .registry = registry, .ranges = ranges,
        .context = context,
        .next = registry->trap_code, .link = &registry->trap_code
    };
    if (code->next) code->next->link = &code->next;
    registry->trap_code = code;
    return code;
}

MOONBIT_FFI_EXPORT void wasmoon_set_trap_symbols(jit_trap_code_t *code, void *symbols) {
    code->symbols = symbols;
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
    if (ctx_runtime(ctx)->code_ranges) moonbit_decref(ctx_runtime(ctx)->code_ranges);
    ctx_runtime(ctx)->code_ranges = ranges;
}

static const jit_trap_code_t *find_trap_code(const jit_callable_registry_t *registry, uintptr_t pc) {
    for (const jit_trap_code_t *code = registry ? registry->trap_code : NULL; code; code = code->next) {
        const int64_t *ranges = code->ranges;
        if (contains_pc(ranges, pc)) return code;
    }
    return NULL;
}

MOONBIT_FFI_EXPORT void *wasmoon_find_trap_symbols(jit_trap_code_t *code, int64_t pc) {
    const jit_trap_code_t *owner = find_trap_code(code->registry, (uintptr_t)pc);
    if (!owner || !owner->symbols) return NULL;
    moonbit_incref(owner->symbols);
    return owner->symbols;
}

int is_memory_guard_page_access(jit_context_t *ctx, uintptr_t pc, void *addr) {
    if (!ctx) return 0;
    uintptr_t fault = (uintptr_t)addr;
    if (contains_pc(ctx_runtime(ctx)->code_ranges, pc) &&
        in_memory_guard(ctx_memory0(ctx), fault)) return 1;
    // Multiple live instances may own the same PC but have different memories.
    jit_callable_registry_t *registry = ctx_runtime(ctx)->callable_registry;
    for (const jit_trap_code_t *code = registry ? registry->trap_code : NULL; code; code = code->next) {
        if (!contains_pc(code->ranges, pc)) continue;
        jit_context_t *owner = (void *)(uintptr_t)wasmoon_jit_context_ptr(code->context);
        if (in_memory_guard(ctx_memory0(owner), fault)) return 1;
    }
    return 0;
}

int jit_owns_pc(jit_context_t *ctx, uintptr_t pc) {
    return ctx && (contains_pc(ctx_runtime(ctx)->code_ranges, pc) ||
                   find_trap_code(ctx_runtime(ctx)->callable_registry, pc));
}
