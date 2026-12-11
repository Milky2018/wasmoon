#include "trap_code.h"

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

static const jit_trap_code_t *find_trap_code(const jit_callable_registry_t *registry, uintptr_t pc) {
    for (const jit_trap_code_t *code = registry ? registry->trap_code : NULL; code; code = code->next) {
        const int64_t *ranges = code->ranges;
        int32_t count = Moonbit_array_length(ranges) / 2;
        if (!count || pc < (uintptr_t)ranges[0] || pc >= (uintptr_t)ranges[2 * count - 1]) continue;
        int32_t lo = 0, hi = count;
        while (lo < hi) {
            int32_t mid = lo + (hi - lo) / 2;
            if (pc < (uintptr_t)ranges[2 * mid]) hi = mid;
            else if (pc >= (uintptr_t)ranges[2 * mid + 1]) lo = mid + 1;
            else return code;
        }
    }
    return NULL;
}

MOONBIT_FFI_EXPORT void *wasmoon_find_trap_symbols(jit_trap_code_t *code, int64_t pc) {
    const jit_trap_code_t *owner = find_trap_code(code->registry, (uintptr_t)pc);
    if (!owner || !owner->symbols) return NULL;
    moonbit_incref(owner->symbols);
    return owner->symbols;
}

jit_context_t *trap_context_for_pc(const jit_callable_registry_t *registry, uintptr_t pc) {
    const jit_trap_code_t *owner = find_trap_code(registry, pc);
    return owner ? (jit_context_t *)(uintptr_t)wasmoon_jit_context_ptr(owner->context) : NULL;
}
