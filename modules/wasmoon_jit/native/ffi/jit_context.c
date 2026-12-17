// Copyright 2025
// JIT context management
// Handles allocation, configuration, and lifecycle of jit_context_t

#include "trap.h"
#include "memory_ops.h"
#include "table.h"
#include "gc_roots.h"
#include "exception.h"
#include "continuation.h"
#include "gc_types.h"
#include "native_alloc.h"
#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include "native_env.h"
#include <assert.h>

static int gc_collect_debug_cached = -1;



static int gc_collect_debug_enabled(void) {
    if (gc_collect_debug_cached < 0) {
        gc_collect_debug_cached =
            wasmoon_native_env_truthy(getenv("WASMOON_GC_ALLOC_DEBUG")) ? 1 : 0;
    }
    return gc_collect_debug_cached;
}

static int32_t gc_frame_chain_depth(const jit_context_t *ctx) {
    jit_execution_state_t *state = ctx ? ctx_runtime(ctx)->execution : NULL;
    if (!state) return 0;
    if (!ctx) {
        return 0;
    }
    int32_t depth = 0;
    const wasmoon_gc_frame_t *cur = state->gc_frame_chain_head;
    while (cur) {
        depth++;
        cur = cur->prev;
    }
    return depth;
}

// Function frame storage is part of the allocated native stack, never malloc'd.
_Static_assert(sizeof(wasmoon_gc_function_frame_t) == 32, "function root frame ABI");
_Static_assert(offsetof(wasmoon_gc_function_frame_t, prev) == 0, "root frame previous offset");
_Static_assert(offsetof(wasmoon_gc_function_frame_t, roots) == 8, "root frame words offset");
_Static_assert(offsetof(wasmoon_gc_function_frame_t, mask) == 16, "root frame mask offset");
_Static_assert(offsetof(wasmoon_gc_function_frame_t, slot_count) == 24, "root frame count offset");
_Static_assert(offsetof(wasmoon_gc_function_frame_t, reserved) == 28, "root frame reserved offset");

int32_t jit_copy_root_scopes(const jit_execution_state_t *state, int64_t *destination, int32_t capacity) {
    int64_t total = 0;
    for (const wasmoon_gc_function_frame_t *frame = state ? state->gc_function_frame_head : NULL;
         frame; frame = frame->prev) {
        if (frame->slot_count < 0 || !frame->roots || !frame->mask) return -1;
        for (int32_t slot = 0; slot < frame->slot_count; ++slot) {
            if ((frame->mask[(uint32_t)slot / 64] >> ((uint32_t)slot % 64)) & 1) {
                if (total == capacity) return -1;
                if (destination) destination[total] = frame->roots[slot];
                ++total;
            }
        }
    }
    for (const wasmoon_gc_root_scope_t *scope = state ? state->gc_root_scope_head : NULL;
         scope; scope = scope->prev) {
        int32_t count = scope->root_count;
        if (count < 0 || count > capacity - total || (count > 0 && !scope->roots)) return -1;
        if (destination && count > 0) {
            memcpy(destination + total, scope->roots, (size_t)count * sizeof(int64_t));
        }
        total += count;
    }
    return (int32_t)total;
}

void WASMOON_GUEST_ABI gc_function_frame_enter_impl(jit_context_t *ctx, wasmoon_gc_function_frame_t *frame,
    const int64_t *roots, const uint64_t *mask, int32_t slot_count) {
    jit_context_t *active = get_current_jit_context_fast();
    if (active) ctx = active;
    jit_execution_state_t *state = ctx ? ctx_runtime(ctx)->execution : NULL;
    if (!state || !frame || !roots || !mask || slot_count <= 0) {
        g_trap_code = 99;
        siglongjmp(g_trap_jmp_buf, 1);
    }
    frame->prev = state->gc_function_frame_head;
    frame->roots = roots;
    frame->mask = mask;
    frame->slot_count = slot_count;
    frame->reserved = 0;
    state->gc_function_frame_head = frame;
}

void WASMOON_GUEST_ABI gc_function_frame_leave_impl(jit_context_t *ctx, wasmoon_gc_function_frame_t *frame) {
    jit_context_t *active = get_current_jit_context_fast();
    if (active) ctx = active;
    jit_execution_state_t *state = ctx ? ctx_runtime(ctx)->execution : NULL;
    if (!state || state->gc_function_frame_head != frame) {
        g_trap_code = 99;
        siglongjmp(g_trap_jmp_buf, 1);
    }
    state->gc_function_frame_head = frame->prev;
}

static int32_t gc_table_roots(const jit_context_t *ctx, int64_t *destination, int32_t capacity) {
    size_t total = 0;
    void ***tables = ctx_tables(ctx);
    const size_t *sizes = ctx_table_sizes(ctx);
    int32_t table_count = tables && sizes && ctx_table_count(ctx) > 1 ? ctx_table_count(ctx) : 1;
    for (int32_t table = 0; table < table_count; ++table) {
        void **entries = table == 0 ? ctx_table0_base(ctx) : tables[table];
        size_t size = table == 0 ? ctx_table0_elements(ctx) : sizes[table];
        if (!entries || size == 0) continue;
        if (size > (size_t)capacity - total) return -1;
        if (destination) {
            for (size_t i = 0; i < size; ++i) {
                destination[total + i] = (int64_t)(uintptr_t)entries[i * 2];
            }
        }
        total += size;
    }
    return (int32_t)total;
}

// ============ Context Allocation ============

// Consume a MoonBit external-pointer array. Its entries do not own code.
jit_context_t *alloc_context_with_layout(void **functions, uint8_t *layout) {
    size_t abi_size = sizeof(jit_context_t);
    if (layout) {
        if (Moonbit_array_length(layout) != JIT_CONTEXT_PACKED_LAYOUT_BYTES) goto invalid;
        int32_t fields[JIT_CONTEXT_DESCRIPTOR_WORDS] = {0};
        for (int i = 0; i < 18; ++i) fields[i] = context_layout_field(layout, i);
        for (int i = 23; i < JIT_CONTEXT_DESCRIPTOR_WORDS; ++i) fields[i] = context_layout_field(layout, i);
        // The MoonBit layout builder is authoritative. Validate all native spans
        // before allocation so raw FFI callers cannot construct overlapping views.
        if (fields[23] < 0) goto invalid;
        abi_size = (size_t)fields[23];
        for (int i = 0; i < 18; ++i) {
            int width = (i == 8 || i == 9 || i == 13 || i == 14) ? 4 : 8;
            int offset = fields[i];
            if (offset == -1) continue;
            if (offset < 0 || offset % width || (size_t)offset + width > abi_size) goto invalid;
            for (int j = 0; j < i; ++j) {
                int jw = (j == 8 || j == 9 || j == 13 || j == 14) ? 4 : 8;
                if (fields[j] >= 0 && offset < fields[j] + jw && fields[j] < offset + width) goto invalid;
            }
        }
        if (fields[3] < 0 || fields[9] < 0 || fields[14] < 0 ||
            fields[15] < 0 || fields[16] < 0 || fields[17] < 0) goto invalid;
        for (int i = 24; i <= 27; ++i) {
            int count = fields[i == 24 ? 28 : 29];
            if (fields[i] < 0 || fields[i] % 8 || count < 0 ||
                (uint64_t)fields[i] + (uint64_t)count * 8 > abi_size) goto invalid;
            for (int j = 0; j < 18; ++j) {
                int width = (j == 8 || j == 9 || j == 13 || j == 14) ? 4 : 8;
                if (count && fields[j] >= 0 && fields[j] + width > fields[24]) goto invalid;
            }
            if (i > 24 && fields[i] < fields[i - 1] + (int64_t)fields[i == 25 ? 28 : 29] * 8) goto invalid;
        }
        {
            int count = fields[JIT_CONTEXT_INLINE_GLOBALS_COUNT_FIELD];
            int inline_off = fields[JIT_CONTEXT_INLINE_GLOBALS_OFFSET_FIELD];
            if (inline_off < 0 || inline_off % 8 || count < 0 ||
                (uint64_t)inline_off + (uint64_t)count * 8 > abi_size ||
                inline_off < fields[27] + (int64_t)fields[29] * 8) goto invalid;
            for (int j = 0; j < 18; ++j) {
                int width = (j == 8 || j == 9 || j == 13 || j == 14) ? 4 : 8;
                if (count && fields[j] >= 0 && fields[j] + width > inline_off) goto invalid;
            }
        }
    }
    jit_runtime_state_t *runtime = wasmoon_native_calloc(1, sizeof(*runtime) + abi_size);
    if (!runtime) goto invalid;
    runtime->layout = layout;
    jit_context_t *ctx = (jit_context_t *)(runtime + 1);
    if (ctx_memory0_size_address(ctx)) atomic_init(ctx_memory0_size_address(ctx), 0);
    ctx_set_func_table(ctx, functions);
    ctx_set_func_count(ctx, Moonbit_array_length(functions));
    ctx_set_debug_current_func_idx(ctx, -1);
    return ctx;
invalid:
    moonbit_decref(functions);
    if (layout) moonbit_decref(layout);
    return NULL;
}

jit_context_t *alloc_context_with_functions(void **functions) {
    return alloc_context_with_layout(functions, NULL);
}

jit_context_t *alloc_context_internal(int func_count) {
    if (func_count < 0) return NULL;
    return alloc_context_with_functions(moonbit_make_extern_ref_array(func_count, NULL));
}

// RC-owned descriptor storage. Shared tables are immutable; compatibility
// setters detach a private copy before replacement. Bind only outside execution.
typedef struct {
    int32_t count;
    int32_t shared;
    wasmoon_gc_safepoint_table_t entries[];
} jit_safepoint_owner_t;

static jit_safepoint_owner_t *safepoint_owner(wasmoon_gc_safepoint_table_t *entries) {
    return (jit_safepoint_owner_t *)((char *)entries - offsetof(jit_safepoint_owner_t, entries));
}

static void gc_release_safepoint_table(wasmoon_gc_safepoint_table_t *table) {
    if (table->stackmap_blob) moonbit_decref((void *)table->stackmap_blob);
    if (table->code_offsets) moonbit_decref((void *)table->code_offsets);
    if (table->allocation_roots) moonbit_decref((void *)table->allocation_roots);
    memset(table, 0, sizeof(*table));
}

static uint32_t safepoint_u32(const uint8_t *p) {
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 |
        (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

// Decode only the allocation operand descriptors. Return-PC frame maps have
// their own locations; a record without operand indices cannot select inputs.
static int decode_allocation_roots(wasmoon_gc_safepoint_table_t *table) {
    const uint8_t *blob = table->stackmap_blob;
    size_t size = table->stackmap_blob_size;
    uint32_t count = table->safepoint_count;
    if (!size) return count == 0;
    if (!blob || size < 8 || safepoint_u32(blob) != 2 ||
        safepoint_u32(blob + 4) != count || count > (size - 8) / 8 ||
        count > ((UINT32_C(1) << 30) - 1) / (3 * sizeof(uint32_t))) return 0;
    // Prefix maxima preserve the operand-prefix contract: a safepoint can
    // describe more live roots than this allocation's staged input buffer.
    size_t slots = (size_t)count * 3 + (size - 8 - (size_t)count * 8) / 4;
    if (slots > ((UINT32_C(1) << 30) - 1) / sizeof(uint32_t)) return 0;
    uint32_t *decoded = slots ?
        (uint32_t *)moonbit_make_int32_array((int32_t)slots, 0) : NULL;
    size_t prefix = (size_t)count * 3;
    size_t at = 8;
    for (uint32_t i = 0; i < count; ++i) {
        if (size - at < 8) goto invalid;
        uint32_t roots = safepoint_u32(blob + at);
        uint32_t indices = safepoint_u32(blob + at + 4);
        at += 8;
        size_t remaining_headers = (size_t)(count - i - 1) * 8;
        if (size - at < remaining_headers || roots > INT32_MAX ||
            indices > (size - at - remaining_headers) / 4 ||
            (indices && roots > indices)) goto invalid;
        uint32_t max_index = 0;
        for (uint32_t j = 0; j < indices; ++j) {
            uint32_t index = safepoint_u32(blob + at + (size_t)j * 4);
            if (index > INT32_MAX) goto invalid;
            if (index > max_index) max_index = index;
            decoded[prefix + j] = max_index;
        }
        decoded[i * 3] = roots;
        decoded[i * 3 + 1] = roots && !indices ? UINT32_MAX : (uint32_t)prefix;
        decoded[i * 3 + 2] = (uint32_t)at;
        at += (size_t)indices * 4;
        prefix += indices;
    }
    if (at != size) goto invalid;
    table->allocation_roots = decoded;
    return 1;
invalid:
    if (decoded) moonbit_decref(decoded);
    return 0;
}

static void finalize_safepoints(void *payload) {
    jit_safepoint_owner_t *owner = payload;
    for (int32_t i = 0; i < owner->count; ++i) gc_release_safepoint_table(&owner->entries[i]);
}

uint32_t gc_safepoint_owner_size(int32_t count) {
    // MoonBit runtime.c stores the external payload size in 30 metadata bits.
    // Check before multiplication, including on 32-bit hosts.
    const uint32_t max_payload = (UINT32_C(1) << 30) - 1;
    if (count < 0 || (size_t)count >
        (max_payload - sizeof(jit_safepoint_owner_t)) / sizeof(wasmoon_gc_safepoint_table_t)) return 0;
    return (uint32_t)(sizeof(jit_safepoint_owner_t) +
                      (size_t)count * sizeof(wasmoon_gc_safepoint_table_t));
}

MOONBIT_FFI_EXPORT int32_t wasmoon_jit_safepoint_payload_fits(int32_t count) {
    return gc_safepoint_owner_size(count) != 0;
}

static jit_safepoint_owner_t *new_safepoints(int32_t count, int shared) {
    uint32_t size = gc_safepoint_owner_size(count);
    if (!size) return NULL;
    jit_safepoint_owner_t *owner = moonbit_make_external_object(finalize_safepoints, size);
    memset(owner, 0, size);
    owner->count = count;
    owner->shared = shared;
    return owner;
}

MOONBIT_FFI_EXPORT void *wasmoon_jit_prepare_safepoints(uint8_t **blobs, int32_t **offsets) {
    int32_t count = Moonbit_array_length(blobs);
    if (count != Moonbit_array_length(offsets)) return NULL;
    jit_safepoint_owner_t *owner = new_safepoints(count, 1);
    if (!owner) return NULL;
    for (int32_t i = 0; i < count; ++i) {
        wasmoon_gc_safepoint_table_t *table = &owner->entries[i];
        table->stackmap_blob_size = Moonbit_array_length(blobs[i]);
        table->safepoint_count = Moonbit_array_length(offsets[i]);
        if (table->stackmap_blob_size) { table->stackmap_blob = blobs[i]; moonbit_incref(blobs[i]); }
        if (table->safepoint_count) { table->code_offsets = (uint32_t *)offsets[i]; moonbit_incref(offsets[i]); }
        if (!decode_allocation_roots(table)) {
            moonbit_decref(owner);
            return NULL;
        }
    }
    return owner;
}

MOONBIT_FFI_EXPORT int32_t wasmoon_jit_prepared_safepoints_valid(void *payload) {
    return payload != NULL;
}

MOONBIT_FFI_EXPORT int32_t wasmoon_jit_bind_prepared_safepoints(void *context, void *payload) {

    jit_context_t *ctx = (jit_context_t *)(uintptr_t)wasmoon_jit_context_ptr(context);
    jit_safepoint_owner_t *owner = payload;
    if (!ctx || !owner || owner->count > ctx_func_count(ctx)) return 0;
    moonbit_incref(owner);
    if (ctx_runtime(ctx)->gc_func_safepoint_tables)
        moonbit_decref(safepoint_owner(ctx_runtime(ctx)->gc_func_safepoint_tables));
    ctx_runtime(ctx)->gc_func_safepoint_tables = owner->entries;
    ctx_runtime(ctx)->gc_func_safepoint_table_count = owner->count;
    ctx_runtime(ctx)->gc_safepoint_table = NULL;
    return 1;
}

// ============ Context Free ============


void free_context_internal(jit_context_t *ctx) {
    if (!ctx) return;
    if (ctx_runtime(ctx)->code_ranges) moonbit_decref(ctx_runtime(ctx)->code_ranges);
    continuation_arena_release(ctx_runtime(ctx)->continuation_arena);
    continuation_types_free(ctx);
    exception_arena_release(ctx_runtime(ctx)->exception_arena);
    ctx_set_gc_heap_internal(ctx, NULL);

    ctx_clear_segments_internal(ctx);

    // Free context-owned memory0 (guarded allocations are large and must not leak)
    if (ctx_runtime(ctx)->owns_memory0 && ctx_memory0(ctx)) {
        wasmoon_jit_free_memory_desc(ctx_memory0(ctx));
        ctx_set_memory0(ctx, NULL);
        ctx_set_memory0_base(ctx, NULL);
        ctx_set_memory0_size(ctx, 0);
        ctx_runtime(ctx)->owns_memory0 = 0;
    }

    if (ctx_func_table(ctx)) moonbit_decref(ctx_func_table(ctx));
    if (ctx_runtime(ctx)->nova_cells) moonbit_decref(ctx_runtime(ctx)->nova_cells);
    if (ctx_runtime(ctx)->nova_targets) moonbit_decref(ctx_runtime(ctx)->nova_targets);
    ctx_clear_table_bindings(ctx);
    if (!ctx_runtime(ctx)->layout) {
        free(ctx_tables(ctx));
        free(ctx_table_sizes(ctx));
        free(ctx_table_max_sizes(ctx));
    }
    ctx_set_globals_internal(ctx, NULL);
    if (ctx_runtime(ctx)->callable_local_types)
        moonbit_decref(ctx_runtime(ctx)->callable_local_types);
    if (ctx_runtime(ctx)->callable_registry)
        moonbit_decref(ctx_runtime(ctx)->callable_registry);
    if (ctx_runtime(ctx)->callable_tags)
        moonbit_decref(ctx_runtime(ctx)->callable_tags);
    if (ctx_runtime(ctx)->callable_functions)
        moonbit_decref(ctx_runtime(ctx)->callable_functions);
    if (ctx_runtime(ctx)->gc_func_table) moonbit_decref(ctx_runtime(ctx)->gc_func_table);

    // Release each managed descriptor retained by the multi-memory array.
    if (ctx_memories(ctx)) {
        for (int i = 0; i < ctx_memory_count(ctx); ++i) {
            if (ctx_memories(ctx)[i]) moonbit_decref(ctx_memories(ctx)[i]);
        }
        if (!ctx_runtime(ctx)->layout) free(ctx_memories(ctx));
    }

    if (ctx_runtime(ctx)->gc_type_cache) {
        moonbit_decref(ctx_runtime(ctx)->gc_type_cache);
    }
    if (ctx_runtime(ctx)->gc_canonical_indices) {
        moonbit_decref(ctx_runtime(ctx)->gc_canonical_indices);
    }
    if (ctx_runtime(ctx)->gc_func_type_indices) {
        moonbit_decref(ctx_runtime(ctx)->gc_func_type_indices);
    }
    jit_execution_state_clear(ctx_runtime(ctx)->execution);
    free(ctx_runtime(ctx)->execution);
    ctx_runtime(ctx)->execution = NULL;
    if (ctx_runtime(ctx)->gc_func_safepoint_tables) {
        moonbit_decref(safepoint_owner(ctx_runtime(ctx)->gc_func_safepoint_tables));
        ctx_runtime(ctx)->gc_func_safepoint_tables = NULL;
    }
    ctx_runtime(ctx)->gc_func_safepoint_table_count = 0;

    // Free hostcall callback closure (if registered).
    if (ctx_runtime(ctx)->hostcall_callback_data) {
        moonbit_decref(ctx_runtime(ctx)->hostcall_callback_data);
        ctx_runtime(ctx)->hostcall_callback_data = NULL;
    }
    ctx_runtime(ctx)->hostcall_callback = NULL;

    // Free cancellation callback closure (if registered).
    if (ctx_runtime(ctx)->control_defaults.cancellation_callback_data) {
        moonbit_decref(ctx_runtime(ctx)->control_defaults.cancellation_callback_data);
        ctx_runtime(ctx)->control_defaults.cancellation_callback_data = NULL;
    }
    ctx_runtime(ctx)->control_defaults.cancellation_callback = NULL;

    if (ctx_runtime(ctx)->layout) moonbit_decref(ctx_runtime(ctx)->layout);
    free(ctx_runtime(ctx));
}

// ============ Context Setters ============

void ctx_refresh_memory0_fast_fields(jit_context_t *ctx) {
    if (!ctx) return;
    if (!ctx_memory0(ctx)) {
        ctx_set_memory0_base(ctx, NULL);
        ctx_set_memory0_size(ctx, 0);
        return;
    }
    ctx_set_memory0_base(ctx, ctx_memory0(ctx)->base);
    atomic_store_explicit(
        ctx_memory0_size_address(ctx),
        atomic_load_explicit(&ctx_memory0(ctx)->current_length, memory_order_relaxed),
        memory_order_relaxed
    );
}

// Consume the RC array of borrowed runtime global-cell addresses.
void ctx_set_globals_internal(jit_context_t *ctx, int64_t *globals) {
    if (ctx) {
        const uint8_t *layout = ctx_runtime(ctx)->layout;
        if (layout) {
            int32_t cap = context_layout_field(layout, JIT_CONTEXT_INLINE_GLOBALS_COUNT_FIELD);
            int32_t off = context_layout_field(layout, JIT_CONTEXT_INLINE_GLOBALS_OFFSET_FIELD);
            if (cap > 0 && off >= 0) {
                int64_t *inline_cells = (int64_t *)((char *)ctx + off);
                int32_t len = globals ? (int32_t)Moonbit_array_length(globals) : 0;
                int32_t copy = len < cap ? len : cap;
                if (copy > 0) {
                    memcpy(inline_cells, globals, (size_t)copy * sizeof(int64_t));
                }
                if (copy < cap) {
                    memset(inline_cells + copy, 0, (size_t)(cap - copy) * sizeof(int64_t));
                }
            }
        }
        if (ctx_globals_address(ctx)) {
            int64_t *previous = ctx_globals(ctx);
            ctx_set_globals(ctx, globals);
            globals = previous;
        }
    }
    if (globals) moonbit_decref(globals);
}

// ============ GC Heap Support ============

void ctx_clear_gc_offset_struct_bindings(jit_context_t *ctx) {
    jit_runtime_state_t *state = ctx_runtime(ctx);
    free(state->gc_offset_struct_bindings);
    state->gc_offset_struct_bindings = NULL;
}

static void rebuild_gc_offset_struct_bindings(jit_context_t *ctx, GcHeap *heap) {
    jit_runtime_state_t *state = ctx_runtime(ctx);
    ctx_clear_gc_offset_struct_bindings(ctx);
    if (!heap || !heap->offset_view_ids || !state->gc_offset_struct_bindings_enabled ||
        !state->callable_local_types) return;

    size_t count = state->callable_local_type_count;
    gc_offset_struct_binding_t *bindings = NULL;
    for (size_t i = 0; i < count; i++) {
        int32_t identity = state->callable_local_types[i];
        const GcTypeLayout *layout = gc_heap_layout(heap, identity);
        if (!layout || layout->kind != GC_KIND_STRUCT) continue;
        if (!bindings) {
            bindings = wasmoon_native_calloc(count, sizeof(*bindings));
            if (!bindings) return;
        }
        bindings[i].header = ((uint64_t)(identity + 1) << 32) | (uint32_t)layout->count;
        bindings[i].prefix_shape = layout->prefix_shape;
    }
    state->gc_offset_struct_bindings = bindings;
}

void ctx_set_gc_heap_internal(jit_context_t *ctx, GcHeap *heap) {
    if (!ctx) return;

    heap = gc_heap_live(heap);
    if (ctx_gc_heap(ctx) != heap) {
        if (heap) moonbit_incref(heap);
        GcHeap *old = ctx_gc_heap(ctx);
        ctx_set_gc_heap(ctx, heap);
        rebuild_gc_offset_struct_bindings(ctx, heap);
        if (old) moonbit_decref(old);
    }
    if (heap) {
        // Set up pointers for inline allocation
        ctx_set_gc_heap_ptr(ctx, heap->data + heap->size);
        ctx_set_gc_heap_limit(ctx, gc_heap_allocation_limit(heap));
    } else {
        ctx_set_gc_heap_ptr(ctx, NULL);
        ctx_set_gc_heap_limit(ctx, NULL);
    }
}

void ctx_update_gc_heap_ptr_internal(jit_context_t *ctx) {
    if (!ctx || !ctx_gc_heap(ctx)) return;

    GcHeap *heap = (GcHeap *)ctx_gc_heap(ctx);
    ctx_set_gc_heap_ptr(ctx, heap->data + heap->size);
    ctx_set_gc_heap_limit(ctx, gc_heap_allocation_limit(heap));
}

int32_t ctx_gc_begin_frame_internal(jit_context_t *ctx, uintptr_t frame_id) {
    jit_execution_state_t *state = ctx ? ctx_execution(ctx) : NULL;
    if (!state) return 0;
    wasmoon_gc_frame_t *frame = (wasmoon_gc_frame_t *)wasmoon_native_malloc(sizeof(wasmoon_gc_frame_t));
    if (!frame) return 0;
    frame->prev = state->gc_frame_chain_head;
    frame->frame_id = frame_id;
    frame->table = ctx_runtime(ctx)->gc_safepoint_table;
    state->gc_frame_chain_head = frame;
    return 1;
}

void ctx_gc_end_frame_internal(jit_context_t *ctx) {
    jit_execution_state_t *state = ctx ? ctx_runtime(ctx)->execution : NULL;
    if (!state || !state->gc_frame_chain_head) return;
    wasmoon_gc_frame_t *top = state->gc_frame_chain_head;
    state->gc_frame_chain_head = top->prev;
    free(top);
}


int32_t ctx_gc_push_root_scope_internal(
    jit_context_t *ctx,
    const int64_t *roots,
    int32_t root_count
) {
    if (!ctx || root_count < 0 || (root_count > 0 && !roots)) {
        return 0;
    }
    jit_execution_state_t *state = ctx_execution(ctx);
    if (!state) return 0;
    wasmoon_gc_root_scope_t *scope = state->gc_root_scope_free;
    if (!scope) {
        scope = wasmoon_native_calloc(1, sizeof(*scope));
        if (!scope) return 0;
        state->gc_root_scope_free = scope;
    }
    if (root_count > scope->root_capacity) {
        int64_t *roots_copy = wasmoon_native_realloc(scope->roots,
            (size_t)root_count * sizeof(int64_t));
        if (!roots_copy) return 0;
        scope->roots = roots_copy;
        scope->root_capacity = root_count;
    }
    state->gc_root_scope_free = scope->prev;
    scope->prev = state->gc_root_scope_head;
    scope->root_count = root_count;
    if (root_count > 0) {
        memcpy(scope->roots, roots, (size_t)root_count * sizeof(int64_t));
    }
    state->gc_root_scope_head = scope;
    return 1;
}

void ctx_gc_pop_root_scope_internal(jit_context_t *ctx) {
    jit_execution_state_t *state = ctx ? ctx_runtime(ctx)->execution : NULL;
    if (!state || !state->gc_root_scope_head) {
        return;
    }
    wasmoon_gc_root_scope_t *scope = state->gc_root_scope_head;
    state->gc_root_scope_head = scope->prev;
    scope->root_count = 0;
    scope->prev = state->gc_root_scope_free;
    state->gc_root_scope_free = scope;
}

void ctx_gc_restore_root_scopes_internal(
    jit_context_t *ctx,
    wasmoon_gc_root_scope_t *marker
) {
    jit_execution_state_t *state = ctx ? ctx_runtime(ctx)->execution : NULL;
    if (!state) {
        return;
    }
    while (state->gc_root_scope_head && state->gc_root_scope_head != marker) {
        ctx_gc_pop_root_scope_internal(ctx);
    }
    if (marker && state->gc_root_scope_head != marker) {
        ctx_gc_clear_root_scopes_internal(ctx);
    }
}

void jit_execution_clear_root_scopes(jit_execution_state_t *state) {
    // Release both live and cached scopes at execution teardown. Cached copies
    // are never traversed by the root enumerator.
    wasmoon_gc_root_scope_t *lists[2] = {
        state->gc_root_scope_head, state->gc_root_scope_free
    };
    for (int i = 0; i < 2; i++) {
        wasmoon_gc_root_scope_t *scope = lists[i];
        while (scope) {
            wasmoon_gc_root_scope_t *next = scope->prev;
            free(scope->roots);
            free(scope);
            scope = next;
        }
    }
    state->gc_function_frame_head = NULL;
    state->gc_root_scope_head = NULL;
    state->gc_root_scope_free = NULL;
}

void ctx_gc_clear_root_scopes_internal(jit_context_t *ctx) {
    if (ctx && ctx_runtime(ctx)->execution)
        jit_execution_clear_root_scopes(ctx_runtime(ctx)->execution);
}

jit_execution_state_t *ctx_execution_fallback(const jit_context_t *ctx) {
    jit_execution_state_t *state = wasmoon_native_calloc(1, sizeof(*state));
    if (!state) return NULL;
    ctx_runtime(ctx)->execution = state;
    return state;
}

void jit_execution_state_clear(jit_execution_state_t *state) {
    if (!state) return;
    exception_reset_execution_state(state);
    while (state->gc_frame_chain_head) {
        wasmoon_gc_frame_t *frame = state->gc_frame_chain_head;
        state->gc_frame_chain_head = frame->prev;
        free(frame);
    }
    free(state->gc_root_scratch);
    memset(state, 0, sizeof(*state));
}

void ctx_gc_set_safepoint_table_internal(
    jit_context_t *ctx,
    const wasmoon_gc_safepoint_table_t *table
) {
    if (!ctx) return;
    ctx_runtime(ctx)->gc_safepoint_table = table;
}

static int32_t gc_alloc_func_safepoint_tables(jit_context_t *ctx) {
    if (!ctx) {
        return 0;
    }
    wasmoon_gc_safepoint_table_t *old = ctx_runtime(ctx)->gc_func_safepoint_tables;
    if (old && !safepoint_owner(old)->shared) return 1;
    int32_t count = ctx_func_count(ctx);
    if (count <= 0) return 0;
    jit_safepoint_owner_t *owner = new_safepoints(count, 0);
    if (!owner) return 0;
    if (old) {
        int32_t old_count = ctx_runtime(ctx)->gc_func_safepoint_table_count;
        for (int32_t i = 0; i < old_count; ++i) {
            owner->entries[i] = old[i];
            if (old[i].stackmap_blob) moonbit_incref((void *)old[i].stackmap_blob);
            if (old[i].code_offsets) moonbit_incref((void *)old[i].code_offsets);
            if (old[i].allocation_roots) moonbit_incref((void *)old[i].allocation_roots);
            if (ctx_runtime(ctx)->gc_safepoint_table == &old[i])
                ctx_runtime(ctx)->gc_safepoint_table = &owner->entries[i];
        }
        moonbit_decref(safepoint_owner(old));
    }
    ctx_runtime(ctx)->gc_func_safepoint_tables = owner->entries;
    ctx_runtime(ctx)->gc_func_safepoint_table_count = count;
    return 1;
}

static int32_t bind_func_safepoints(
    jit_context_t *ctx, int32_t func_idx, uint8_t *blob, int32_t blob_size,
    int32_t *offsets, int32_t count
) {
    if (!ctx || func_idx < 0 || func_idx >= ctx_func_count(ctx)) return 0;
    if (!blob_size && !count && !ctx_runtime(ctx)->gc_func_safepoint_tables) return 1;
    blob = blob_size ? blob : NULL;
    offsets = count ? offsets : NULL;
    // A caller may rebind exactly the currently retained payloads.
    if (blob) moonbit_incref(blob);
    if (offsets) moonbit_incref(offsets);
    wasmoon_gc_safepoint_table_t candidate = {
        .stackmap_blob = blob, .stackmap_blob_size = (uint32_t)blob_size,
        .code_offsets = (uint32_t *)offsets, .safepoint_count = (uint32_t)count
    };
    if (!decode_allocation_roots(&candidate) || !gc_alloc_func_safepoint_tables(ctx)) {
        gc_release_safepoint_table(&candidate);
        return 0;
    }
    wasmoon_gc_safepoint_table_t *table = &ctx_runtime(ctx)->gc_func_safepoint_tables[func_idx];
    gc_release_safepoint_table(table);
    *table = candidate;
    return 1;
}

// Legacy raw-pointer input is copied; it must never be passed to RC primitives.
int32_t ctx_gc_set_func_safepoints_internal(
    jit_context_t *ctx, int32_t func_idx, const uint8_t *stackmap_blob,
    int32_t stackmap_blob_size, const int32_t *code_offsets, int32_t safepoint_count
) {
    if (!ctx || func_idx < 0 || func_idx >= ctx_func_count(ctx)) return 0;
    int32_t blob_size = stackmap_blob_size > 0 ? stackmap_blob_size : 0;
    int32_t count = safepoint_count > 0 ? safepoint_count : 0;
    uint8_t *blob = moonbit_make_bytes(blob_size, 0);
    int32_t *offsets = moonbit_make_int32_array(count, 0);
    if (blob_size && stackmap_blob) memcpy(blob, stackmap_blob, (size_t)blob_size);
    if (count && code_offsets) memcpy(offsets, code_offsets, (size_t)count * sizeof(int32_t));
    int32_t result = bind_func_safepoints(ctx, func_idx, blob, blob_size, offsets, count);
    moonbit_decref(blob);
    moonbit_decref(offsets);
    return result;
}

void ctx_gc_use_func_safepoints_internal(
    jit_context_t *ctx,
    int32_t func_idx
) {
    if (!ctx || !ctx_runtime(ctx)->gc_func_safepoint_tables) {
        if (ctx) {
            ctx_runtime(ctx)->gc_safepoint_table = NULL;
        }
        return;
    }
    if (func_idx < 0 || func_idx >= ctx_runtime(ctx)->gc_func_safepoint_table_count) {
        ctx_runtime(ctx)->gc_safepoint_table = NULL;
        return;
    }
    wasmoon_gc_safepoint_table_t *table = &ctx_runtime(ctx)->gc_func_safepoint_tables[func_idx];
    if (table->safepoint_count == 0 && table->stackmap_blob_size == 0) {
        ctx_runtime(ctx)->gc_safepoint_table = NULL;
    } else {
        ctx_runtime(ctx)->gc_safepoint_table = table;
    }
}

int32_t ctx_gc_set_root_scratch_internal(
    jit_context_t *ctx,
    const int64_t *roots,
    int32_t root_count
) {
    if (!ctx) {
        return 0;
    }
    jit_execution_state_t *state = ctx_execution(ctx);
    if (!state) return 0;
    if (root_count <= 0 || !roots) {
        state->gc_root_scratch_len = 0;
        return 1;
    }
    if (root_count > state->gc_root_scratch_cap) {
        int32_t new_cap = state->gc_root_scratch_cap > 0 ? state->gc_root_scratch_cap : 16;
        while (new_cap < root_count) {
            if (new_cap > INT32_MAX / 2) {
                new_cap = root_count;
                break;
            }
            new_cap *= 2;
        }
        int64_t *new_buf = (int64_t *)wasmoon_native_realloc(state->gc_root_scratch, (size_t)new_cap * sizeof(int64_t));
        if (!new_buf) {
            return 0;
        }
        state->gc_root_scratch = new_buf;
        state->gc_root_scratch_cap = new_cap;
    }
    memcpy(state->gc_root_scratch, roots, (size_t)root_count * sizeof(int64_t));
    state->gc_root_scratch_len = root_count;
    return 1;
}

static int32_t collect_gc_with_root_indices(
    jit_context_t *ctx, const int64_t *roots, int32_t root_count,
    const uint8_t *indices, int allocation_collection,
    const GcTypeLayout *operand_layout, int operand_array
);

int32_t gc_collect_for_alloc_internal(
    jit_context_t *ctx, const int64_t *roots, int32_t root_count
) {
    // Public/host collection preserves complete reclamation semantics.
    return collect_gc_with_root_indices(ctx, roots, root_count, NULL, 0, NULL, 0);
}

int32_t gc_collect_for_alloc_indexed_internal(
    jit_context_t *ctx, const int64_t *roots, int32_t root_count,
    const uint8_t *indices, int collection_kind,
    const GcTypeLayout *operand_layout, int operand_array
) {
    return collect_gc_with_root_indices(ctx, roots, root_count, indices, collection_kind,
        operand_layout, operand_array);
}

static int32_t collect_gc_with_root_indices(
    jit_context_t *ctx, const int64_t *roots, int32_t root_count,
    const uint8_t *indices, int allocation_collection,
    const GcTypeLayout *operand_layout, int operand_array
) {
    jit_context_t *activation = get_current_jit_context();
    if (activation && ctx && ctx_gc_heap(activation) == ctx_gc_heap(ctx)) ctx = activation;
    if (!ctx || !ctx_gc_heap(ctx)) {
        return -1;
    }
    jit_execution_state_t *state = ctx_execution(ctx);
    if (!state || state->gc_in_collect) {
        return -1;
    }

    GcHeap *heap = (GcHeap *)ctx_gc_heap(ctx);
    int32_t safe_root_count = root_count > 0 ? root_count : 0;
    int32_t scratch_count = state->gc_root_scratch_len > 0 ? state->gc_root_scratch_len : 0;
    int32_t caller_root_count = jit_copy_root_scopes(state, NULL, INT32_MAX);
    if (caller_root_count < 0) return -1;
    int32_t exception_root_count = exception_copy_activation_roots(ctx, state, NULL, INT32_MAX);
    if (exception_root_count < 0) return -1;
    int32_t spilled_root_count = state->spilled_locals_count > 0 ? state->spilled_locals_count : 0;
    int32_t table_root_count = gc_table_roots(ctx, NULL, INT32_MAX);
    if (table_root_count < 0 ||
        (safe_root_count > 0 && !roots) ||
        (scratch_count > 0 && !state->gc_root_scratch) ||
        (spilled_root_count > 0 && !state->spilled_locals)) {
        return -1;
    }
    int64_t stack_root_count64 =
        (int64_t)safe_root_count +
        scratch_count +
        caller_root_count;
    int64_t store_root_count64 =
        (int64_t)exception_root_count + spilled_root_count;
    int64_t total_roots64 =
        stack_root_count64 + store_root_count64 + table_root_count;
    if (stack_root_count64 > INT32_MAX ||
        store_root_count64 > INT32_MAX ||
        total_roots64 > INT32_MAX) {
        return -1;
    }
    int32_t stack_root_count = (int32_t)stack_root_count64;
    int32_t store_root_count = (int32_t)store_root_count64;
    int32_t total_roots = (int32_t)total_roots64;
    int32_t collected = 0;
    const wasmoon_gc_safepoint_table_t *active_table = ctx_runtime(ctx)->gc_safepoint_table;
    if (state->gc_frame_chain_head && state->gc_frame_chain_head->table) {
        active_table = state->gc_frame_chain_head->table;
    }
    size_t heap_size_before = heap->size;
    int32_t object_count_before = heap->object_count;
    int32_t free_count_before = heap->free_count;

    state->gc_collect_requested = 1;
    state->gc_in_collect = 1;

    int64_t *merged = NULL;
    if (total_roots > 0) {
        merged = (int64_t *)wasmoon_native_malloc((size_t)total_roots * sizeof(int64_t));
        if (!merged) goto snapshot_failed;
        int32_t at = 0;
        if (safe_root_count > 0) {
            if (operand_layout) {
                // Allocation descriptors address staged payload words. Numeric
                // fields are not roots even when their bits resemble a native
                // handle. Keep the borrowed span and null only known scalars;
                // unknown embedding layouts retain their conservative contract.
                for (int32_t i = 0; i < safe_root_count; ++i) {
                    uint32_t index = indices ? safepoint_u32(indices + (size_t)i * 4) : (uint32_t)i;
                    uint32_t field = operand_array ? 0 : index;
                    int numeric = field < (uint32_t)operand_layout->count &&
                        !operand_layout->fields[field].reference;
                    merged[at++] = numeric ? 0 : roots[index];
                }
            } else if (indices) {
                for (int32_t i = 0; i < safe_root_count; ++i)
                    merged[at++] = roots[safepoint_u32(indices + (size_t)i * 4)];
            } else {
                memcpy(&merged[at], roots, (size_t)safe_root_count * sizeof(int64_t));
                at += safe_root_count;
            }
        }
        if (scratch_count > 0) {
            memcpy(&merged[at], state->gc_root_scratch, (size_t)scratch_count * sizeof(int64_t));
            at += scratch_count;
        }
        if (caller_root_count > 0) {
            if (jit_copy_root_scopes(state, merged + at, caller_root_count) != caller_root_count) goto snapshot_failed;
            at += caller_root_count;
        }
        if (exception_copy_activation_roots(ctx, state, merged + at, exception_root_count) != exception_root_count)
            goto snapshot_failed;
        at += exception_root_count;
        if (spilled_root_count > 0) {
            memcpy(merged + at, state->spilled_locals + spilled_root_count,
                (size_t)spilled_root_count * sizeof(int64_t));
            at += spilled_root_count;
        }
        if (table_root_count > 0) {
            if (gc_table_roots(ctx, merged + at, table_root_count) != table_root_count)
                goto snapshot_failed;
        }
    }
    // The precise coordinator copies active roots before tracing. Premarking
    // them here would require a second discovery pass over the whole heap.
    if (!heap->precise_roots) jit_mark_active_gc_roots(heap);
    collected = allocation_collection == GC_COLLECTION_PACKED_SEGMENT
        ? gc_heap_collect_for_packed_segment(heap, merged, total_roots)
        : allocation_collection == GC_COLLECTION_ALLOCATION
            ? gc_heap_collect_for_allocation(heap, merged, total_roots)
            : gc_heap_collect(heap, merged, total_roots);
    free(merged);

    if (gc_collect_debug_enabled()) {
        fprintf(
            stderr,
            "[GC COLLECT] stack_roots=%d store_roots=%d table_roots=%d total=%d collected=%d "
            "heap=%zu/%zu->%zu/%zu objs=%d->%d free=%d->%d\n",
            stack_root_count,
            store_root_count,
            table_root_count,
            total_roots,
            collected,
            heap_size_before,
            heap->capacity,
            heap->size,
            heap->capacity,
            object_count_before,
            heap->object_count,
            free_count_before,
            heap->free_count
        );
        fprintf(
            stderr,
            "[GC COLLECT] frame_depth=%d safepoint_table=%s safepoints=%u stackmap=%u\n",
            gc_frame_chain_depth(ctx),
            active_table ? "set" : "none",
            active_table ? active_table->safepoint_count : 0,
            active_table ? active_table->stackmap_blob_size : 0
        );
    }

    state->gc_in_collect = 0;
    state->gc_collect_requested = 0;
    ctx_update_gc_heap_ptr_internal(ctx);
    return collected;

snapshot_failed:
    free(merged);
    state->gc_in_collect = 0;
    state->gc_collect_requested = 0;
    return -1;
}

void ctx_clear_table_bindings(jit_context_t *ctx) {
    if (!ctx_runtime(ctx)->table_bindings) return;
    for (int i = 0; i < ctx_table_count(ctx); ++i) {
        wasmoon_table_binding_t *binding = &ctx_runtime(ctx)->table_bindings[i];
        wasmoon_table_t *owner = binding->owner;
        if (binding->previous) binding->previous->next = binding->next;
        else owner->bindings = binding->next;
        if (binding->next) binding->next->previous = binding->previous;
        moonbit_decref(owner);
    }
    free(ctx_runtime(ctx)->table_bindings);
    ctx_runtime(ctx)->table_bindings = NULL;
}

void table_publish_layout(wasmoon_table_t *table, void **entries, size_t size) {
    table->entries = entries;
    table->size = size;
    for (wasmoon_table_binding_t *binding = table->bindings; binding; binding = binding->next) {
        jit_context_t *ctx = binding->context;
        ctx_tables(ctx)[binding->index] = entries;
        ctx_table_sizes(ctx)[binding->index] = size;
        if (binding->index == 0) {
            ctx_set_table0_base(ctx, entries);
            ctx_set_table0_elements(ctx, size);
        }
    }
}

// The installer hashes these native declarations for artifact compatibility.
static const int32_t native_layout_fields[] = {
    offsetof(jit_context_t, memory0),
    offsetof(jit_context_t, memory0_base),
    offsetof(jit_context_t, memory0_size),
    offsetof(jit_context_t, func_table),
    offsetof(jit_context_t, table0_base),
    offsetof(jit_context_t, table0_elements),
    offsetof(jit_context_t, globals),
    offsetof(jit_context_t, tables),
    offsetof(jit_context_t, table_count),
    offsetof(jit_context_t, func_count),
    offsetof(jit_context_t, table_sizes),
    offsetof(jit_context_t, table_max_sizes),
    offsetof(jit_context_t, memories),
    offsetof(jit_context_t, memory_count),
    offsetof(jit_context_t, debug_current_func_idx),
    offsetof(jit_context_t, gc_heap_ptr),
    offsetof(jit_context_t, gc_heap_limit),
    offsetof(jit_context_t, gc_heap),
    sizeof(void *),
    sizeof(int64_t),
    0,
    2 * sizeof(void *),
    sizeof(void *),
    offsetof(wasmoon_memory_t, base),
    offsetof(wasmoon_memory_t, current_length),
    (int32_t)offsetof(jit_runtime_state_t, callable_local_types) - (int32_t)offsetof(jit_context_owner_t, abi),
    (int32_t)offsetof(jit_runtime_state_t, callable_local_type_count) - (int32_t)offsetof(jit_context_owner_t, abi),
    offsetof(GcHeap, data),
    offsetof(GcHeap, size),
    offsetof(GcHeap, capacity),
    offsetof(GcHeap, collection_limit),
    offsetof(GcHeap, layouts),
    offsetof(GcHeap, layout_capacity),
    offsetof(GcHeap, identity_pages),
    offsetof(GcHeap, identity_page_capacity),
    offsetof(GcHeap, object_count),
    offsetof(GcHeap, live_objects),
    offsetof(GcHeap, live_count),
    offsetof(GcHeap, live_capacity),
    offsetof(GcHeap, total_allocations),
    offsetof(GcHeap, quota_denied),
    offsetof(GcHeap, byte_reservation),
    offsetof(GcHeap, object_reservation),
    offsetof(GcHeap, allocation_control),
    offsetof(GcAllocationControl, enabled),
    offsetof(GcAllocationControl, attempts),
    offsetof(GcIdentityPage, offsets),
    offsetof(GcIdentityPage, runtime_types),
    offsetof(GcIdentityPage, live_count),
    offsetof(GcTypeLayout, kind),
    offsetof(GcTypeLayout, count),
    offsetof(GcTypeLayout, size),
    offsetof(GcTypeLayout, prefix_shape),
    GC_ID_PAGE_BITS,
    offsetof(GcHeap, identity_window_limit),
    offsetof(GcHeap, identity_window_page),
    offsetof(GcHeap, struct_views),
    offsetof(GcStructViewCache, reference),
    offsetof(GcStructViewCache, identity),
    offsetof(GcStructViewCache, fields),
    offsetof(GcStructViewCache, shape),
    offsetof(GcStructViewCache, payload),
    GC_STRUCT_VIEW_CACHE_BITS,
    offsetof(GcHeap, array_views),
    offsetof(GcArrayViewCache, reference),
    offsetof(GcArrayViewCache, view),
    GC_ARRAY_VIEW_CACHE_BITS,
    sizeof(GcArrayViewCache),
    (int32_t)offsetof(jit_runtime_state_t, callable_registry) - (int32_t)offsetof(jit_context_owner_t, abi),
    offsetof(jit_callable_registry_t, parents),
    offsetof(jit_callable_registry_t, type_count),
    offsetof(GcHeap, offset_ids),
    offsetof(GcHeader, flags),
    offsetof(GcHeader, reserved),
    sizeof(GcHeader),
    offsetof(GcHeap, offset_view_ids),
    (int32_t)offsetof(jit_runtime_state_t, gc_offset_struct_bindings) - (int32_t)offsetof(jit_context_owner_t, abi),
    offsetof(jit_callable_registry_t, function_origin),
    offsetof(jit_callable_registry_t, direct_span),
    offsetof(jit_callable_registry_t, function_positions),
    offsetof(jit_callable_registry_t, function_pointers),
    (int32_t)offsetof(jit_runtime_state_t, nova_cells) - (int32_t)offsetof(jit_context_owner_t, abi),
    (int32_t)offsetof(jit_runtime_state_t, nova_targets) - (int32_t)offsetof(jit_context_owner_t, abi),
};

// Managed callable binding shares the context lifecycle translation unit.

MOONBIT_FFI_EXPORT int32_t wasmoon_jit_bind_nova(
    void *managed_context, int64_t *cells, int64_t *targets
) {
    jit_context_t *ctx = (jit_context_t *)(uintptr_t)wasmoon_jit_context_ptr(managed_context);
    if (!ctx || ctx_runtime(ctx)->nova_cells ||
        Moonbit_array_length(targets) != ctx_func_count(ctx) ||
        Moonbit_array_length(cells) != 2LL * ctx_func_count(ctx)) return 0;
    moonbit_incref(cells);
    moonbit_incref(targets);
    ctx_runtime(ctx)->nova_cells = cells;
    ctx_runtime(ctx)->nova_targets = targets;
    return 1;
}


MOONBIT_FFI_EXPORT void wasmoon_jit_bind_callable_registry(
    void *managed_context, void *registry,
    int32_t *local_types, int32_t *tags, int32_t *functions, int32_t snapshot_locals
) {
    jit_context_t *ctx = (jit_context_t *)(uintptr_t)wasmoon_jit_context_ptr(managed_context);
    if (!ctx) return;
    // Preserve the legacy empty-local-map fallback while retaining nonempty arrays.
    int32_t local_count = Moonbit_array_length(local_types);
    int32_t tag_count = Moonbit_array_length(tags);
    int32_t function_count = Moonbit_array_length(functions);
    int32_t *locals = local_count ? local_types : NULL;
    int32_t *tag_map = tag_count ? tags : NULL;
    int32_t *function_map = function_count ? functions : NULL;
    moonbit_incref(registry);
    if (locals) moonbit_incref(locals);
    if (tag_map) moonbit_incref(tag_map);
    if (function_map) moonbit_incref(function_map);
    jit_runtime_state_t *state = ctx_runtime(ctx);
    if (state->callable_registry) moonbit_decref(state->callable_registry);
    if (state->callable_local_types) moonbit_decref(state->callable_local_types);
    if (state->callable_tags) moonbit_decref(state->callable_tags);
    if (state->callable_functions) moonbit_decref(state->callable_functions);
    state->callable_registry = registry;
    state->callable_local_types = locals;
    state->callable_local_type_count = local_count;
    state->callable_tags = tag_map;
    state->callable_tag_count = tag_count;
    state->callable_functions = function_map;
    state->callable_function_count = function_count;
    state->gc_offset_struct_bindings_enabled = snapshot_locals;
    rebuild_gc_offset_struct_bindings(ctx, ctx_gc_heap(ctx));
}

// The MoonBit owner prepares typed arrays. Native helpers only retain/read them.
MOONBIT_FFI_EXPORT void wasmoon_jit_bind_gc_metadata(
    void *managed_context, int32_t *types, int32_t *canonical, int32_t *functions
) {
    jit_context_t *ctx = (jit_context_t *)(uintptr_t)wasmoon_jit_context_ptr(managed_context);
    if (!ctx) return;
    int32_t type_slots = Moonbit_array_length(types);
    int32_t canonical_count = Moonbit_array_length(canonical);
    int32_t function_count = Moonbit_array_length(functions);
    // Retain all inputs first, including aliases of the currently bound arrays.
    types = type_slots ? types : NULL;
    canonical = canonical_count ? canonical : NULL;
    functions = function_count ? functions : NULL;
    jit_runtime_state_t *state = ctx_runtime(ctx);
    if (types == state->gc_type_cache && canonical == state->gc_canonical_indices &&
        functions == state->gc_func_type_indices) return;
    if (types) moonbit_incref(types);
    if (canonical) moonbit_incref(canonical);
    if (functions) moonbit_incref(functions);
    if (state->gc_type_cache) moonbit_decref(state->gc_type_cache);
    if (state->gc_canonical_indices) moonbit_decref(state->gc_canonical_indices);
    if (state->gc_func_type_indices) moonbit_decref(state->gc_func_type_indices);
    state->gc_type_cache = types;
    state->gc_num_types = type_slots / GC_TYPE_CACHE_STRIDE;
    state->gc_canonical_indices = canonical;
    state->gc_num_canonical = canonical_count;
    state->gc_func_type_indices = functions;
    state->gc_num_funcs = function_count;
}

MOONBIT_FFI_EXPORT int32_t wasmoon_jit_bind_gc_safepoints(
    void *context, int32_t function, uint8_t *blob, int32_t *offsets
) {
    jit_context_t *ctx = (jit_context_t *)(uintptr_t)wasmoon_jit_context_ptr(context);
    return bind_func_safepoints(ctx, function, blob, Moonbit_array_length(blob),
        offsets, Moonbit_array_length(offsets));
}

MOONBIT_FFI_EXPORT void wasmoon_jit_bind_gc_function_addresses(
    void *context, int64_t *addresses
) {
    jit_context_t *ctx = (jit_context_t *)(uintptr_t)wasmoon_jit_context_ptr(context);
    if (!ctx) return;
    int32_t count = Moonbit_array_length(addresses);
    addresses = count ? addresses : NULL;
    if (addresses == ctx_runtime(ctx)->gc_func_table) return;
    if (addresses) moonbit_incref(addresses);
    if (ctx_runtime(ctx)->gc_func_table) moonbit_decref(ctx_runtime(ctx)->gc_func_table);
    ctx_runtime(ctx)->gc_func_table = addresses;
    ctx_runtime(ctx)->gc_func_table_size = count;
}

// These offsets describe the embedding's private prefix without adding fields
// to the module-shaped public VMContext. The codegen revision pins the protocol.
static const int32_t poll_layout_fields[] = {
    (int32_t)offsetof(jit_runtime_state_t, execution) - (int32_t)sizeof(jit_runtime_state_t),
    (int32_t)offsetof(jit_execution_state_t, poll_controls),
    (int32_t)offsetof(jit_invocation_controls_t, cancellation_callback),
    (int32_t)offsetof(jit_invocation_controls_t, scheduling_budget),
    (int32_t)offsetof(jit_execution_state_t, gc_function_frame_head),
    (int32_t)offsetof(jit_runtime_state_t, poll_budget) - (int32_t)sizeof(jit_runtime_state_t)
};

// Supported JIT targets are little-endian. Tests compare these bytes with the portable compiler ABI.
MOONBIT_FFI_EXPORT moonbit_bytes_t wasmoon_codegen_layout(void) {
    static const int32_t inline_layout[] = {
        sizeof(gc_offset_struct_binding_t), offsetof(gc_offset_struct_binding_t, header),
        offsetof(gc_offset_struct_binding_t, prefix_shape), sizeof(GcStructViewCache),
        sizeof(wasmoon_gc_function_frame_t), offsetof(wasmoon_gc_function_frame_t, prev),
        offsetof(wasmoon_gc_function_frame_t, roots), offsetof(wasmoon_gc_function_frame_t, mask),
        offsetof(wasmoon_gc_function_frame_t, slot_count), offsetof(wasmoon_gc_function_frame_t, reserved),
        (int32_t)offsetof(jit_runtime_state_t, gc_offset_struct_bindings) - (int32_t)sizeof(jit_runtime_state_t)
    };
    size_t prefix = sizeof(native_layout_fields) + sizeof(poll_layout_fields);
    moonbit_bytes_t bytes = moonbit_make_bytes((int32_t)(prefix + sizeof(inline_layout)), 0);
    memcpy(bytes + prefix, inline_layout, sizeof(inline_layout));
    memcpy(bytes, native_layout_fields, sizeof(native_layout_fields));
    memcpy(bytes + sizeof(native_layout_fields), poll_layout_fields, sizeof(poll_layout_fields));
    return bytes;
}

#if defined(_MSC_VER) && !defined(__clang__)
WASMOON_DEFINE_GUEST_TARGET(gc_function_frame_enter_impl);
WASMOON_DEFINE_GUEST_TARGET(gc_function_frame_leave_impl);
#endif
