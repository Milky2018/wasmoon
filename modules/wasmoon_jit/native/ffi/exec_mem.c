// Copyright 2025
// Executable memory management for JIT runtime
// Handles mmap/VirtualAlloc for code allocation and cache flushing

#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE
#endif
#ifdef __linux__
#include <sys/statvfs.h>
#endif
#include "quota.h"
#include "native_alloc.h"
#include <string.h>
#include <stdlib.h>
#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#else
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/mman.h>
#include <pthread.h>
#include <unistd.h>
#endif
#ifdef __APPLE__
#include <libkern/OSCacheControl.h>
#endif
#include <errno.h>

#include <stdatomic.h>

static atomic_int live_mappings;
#ifndef _WIN32
static atomic_uintptr_t next_exec_hint;
#endif

// ============ Platform Helpers ============

static size_t get_page_size(void) {
#ifdef _WIN32
    SYSTEM_INFO si;
    GetSystemInfo(&si);
    return si.dwPageSize;
#else
    return (size_t)sysconf(_SC_PAGESIZE);
#endif
}

// ============ Executable Memory Allocation ============

static int64_t alloc_exec_internal(int size, uint32_t *offset_hint) {
    if (size <= 0 || !wasmoon_native_allocation_allowed()) {
        return 0;
    }
    size_t page_size = get_page_size();
    if (!page_size || (size_t)size > SIZE_MAX - (page_size - 1)) return 0;
    size_t alloc_size = ((size_t)size + page_size - 1) & ~(page_size - 1);
    // Only use slack in the original mapping. Never allocate another page.
    if (offset_hint) {
        size_t offset = *offset_hint & (page_size - 1);
        *offset_hint = offset <= alloc_size - size ? (uint32_t)offset : 0;
    }

#ifdef _WIN32
    void *ptr = VirtualAlloc(NULL, alloc_size, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
#else
    void *hint = (void *)atomic_load_explicit(&next_exec_hint, memory_order_relaxed);
#ifdef __APPLE__
    int flags = MAP_PRIVATE | MAP_ANONYMOUS;
#ifdef MAP_JIT
    flags |= MAP_JIT;
#endif
    pthread_jit_write_protect_np(1);
    // Allocate as RWX; use pthread_jit_write_protect_np to toggle W^X on Apple.
    void *ptr = mmap(hint, alloc_size, PROT_READ | PROT_WRITE | PROT_EXEC, flags, -1, 0);
    if (ptr == MAP_FAILED && hint != NULL) {
        ptr = mmap(NULL, alloc_size, PROT_READ | PROT_WRITE | PROT_EXEC, flags, -1, 0);
    }
#else
    // Allocate with WRITE permission first, will change to EXEC after copying.
    void *ptr = mmap(hint, alloc_size, PROT_READ | PROT_WRITE,
                     MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (ptr == MAP_FAILED && hint != NULL) {
        ptr = mmap(NULL, alloc_size, PROT_READ | PROT_WRITE,
                   MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    }
#endif
    if (ptr == MAP_FAILED) {
        return 0;
    }
#endif

    if (!ptr) {
        return 0;
    }

    atomic_fetch_add_explicit(&live_mappings, 1, memory_order_relaxed);
#ifndef _WIN32
    atomic_store_explicit(&next_exec_hint, (uintptr_t)ptr + alloc_size, memory_order_relaxed);
#endif
    return (int64_t)ptr;
}

// ============ Code Copy with Permission Change ============

static int copy_code_internal(int64_t base, uint32_t offset, const uint8_t *src, int size) {
    if (!base || !src || size <= 0) {
        return -1;
    }
    void *ptr = (uint8_t *)base + offset;
#ifdef __APPLE__
    pthread_jit_write_protect_np(0);
#endif
    // Copy code.
    memcpy(ptr, src, (size_t)size);

#ifdef _WIN32
    DWORD ignored = 0;
    if (!VirtualProtect((void *)base, (size_t)size + offset, PAGE_EXECUTE_READ, &ignored)) {
        return -1;
    }
#elif defined(__APPLE__)
    // Re-enable write protection for JIT pages.
    pthread_jit_write_protect_np(1);
#else
    // Change permissions from WRITE to EXEC.
    if (mprotect((void *)base, (size_t)size + offset, PROT_READ | PROT_EXEC) != 0) {
        return -1;
    }
#endif

    // Flush instruction cache
#ifdef _WIN32
    if (!FlushInstructionCache(GetCurrentProcess(), ptr, (SIZE_T)size)) {
        return -1;
    }
#elif defined(__APPLE__)
    sys_icache_invalidate(ptr, (size_t)size);
#elif defined(__aarch64__)
    __builtin___clear_cache(ptr, (char*)ptr + size);
#endif

    return 0;
}

// ============ Free Executable Memory ============

static int free_exec_internal(int64_t address, int size, int mapped) {
#ifdef _WIN32
    (void)size;
    if (mapped) {
        if (!UnmapViewOfFile((void *)address)) return -1;
    } else if (!VirtualFree((void *)address, 0, MEM_RELEASE)) return -1;
#else
    (void)mapped;
    if (munmap((void *)address, (size_t)size) != 0) return -1;
#endif
    atomic_fetch_sub_explicit(&live_mappings, 1, memory_order_relaxed);
    return 0;
}

// ============ Executable Memory FFI Exports ============

typedef struct {
    int64_t ptr; // Mapping base for protection and release.
    uint32_t offset; // Code starts here relative to ptr.
    int32_t size;
    int32_t finalized;
    int32_t code_bytes; // Logical code size, excluding inter-function alignment.
    int mapped;
    wasmoon_reservation_t *reservation;
} managed_exec_code_t;

static void finalize_exec_code(void *self) {
    managed_exec_code_t *code = (managed_exec_code_t *)self;
    if (code->ptr != 0) {
        free_exec_internal(code->ptr, code->size, code->mapped);
        code->ptr = 0;
    }
    if (code->reservation) { moonbit_decref(code->reservation); code->reservation = NULL; }
}

static void *make_managed_exec_code(int64_t ptr, int size, int finalized, int mapped) {
    managed_exec_code_t *payload = (managed_exec_code_t *)moonbit_make_external_object(
        finalize_exec_code,
        sizeof(managed_exec_code_t)
    );
    if (!payload) {
        free_exec_internal(ptr, size, mapped);
        return NULL;
    }
    payload->ptr = ptr;
    payload->offset = 0;
    payload->size = size;
    payload->code_bytes = size;
    payload->finalized = finalized;
    payload->mapped = mapped;
    payload->reservation = NULL;
    return payload;
}

// Retain the opened cache file across validation and any number of private
// installations. An atomic replacement of the path cannot change this handle.
typedef struct {
#ifdef _WIN32
    HANDLE mapping;
#else
    int fd;
#endif
    void *view;
    int64_t size;
    int available;
} code_file_t;

static void close_code_file(void *object) {
    code_file_t *file = object;
#ifdef _WIN32
    if (file->view) UnmapViewOfFile(file->view);
    if (file->mapping) CloseHandle(file->mapping);
#else
    if (file->view) munmap(file->view, file->size);
    if (file->fd >= 0) close(file->fd);
#endif
}

MOONBIT_FFI_EXPORT void *wasmoon_code_file_open(const void *path, int limit) {
    code_file_t *file = moonbit_make_external_object(close_code_file, sizeof(code_file_t));
    memset(file, 0, sizeof(*file));
#ifdef _WIN32
    HANDLE h = CreateFileW(path, GENERIC_READ | GENERIC_EXECUTE,
        FILE_SHARE_READ | FILE_SHARE_DELETE, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h == INVALID_HANDLE_VALUE) return file;
    LARGE_INTEGER length;
    if (!GetFileSizeEx(h, &length)) {
        CloseHandle(h);
        return file;
    }
    file->size = length.QuadPart;
    if (file->size > 0 && file->size <= limit)
        file->mapping = CreateFileMappingW(h, NULL, PAGE_EXECUTE_WRITECOPY, 0, 0, NULL);
    CloseHandle(h);
    if (file->mapping) file->view = MapViewOfFile(file->mapping, FILE_MAP_READ, 0, 0, 0);
#else
    file->fd = open(path, O_RDONLY | O_CLOEXEC);
    struct stat st;
    if (file->fd < 0 || fstat(file->fd, &st) || !S_ISREG(st.st_mode)) return file;
#ifdef __linux__
    // A private writable mapping on noexec cannot be sealed RX at installation.
    struct statvfs fs;
    if (fstatvfs(file->fd, &fs) || (fs.f_flag & ST_NOEXEC)) return file;
#endif
    file->size = st.st_size;
    if (file->size > 0 && file->size <= limit) {
        file->view = mmap(NULL, file->size, PROT_READ, MAP_PRIVATE, file->fd, 0);
        if (file->view == MAP_FAILED) file->view = NULL;
    }
#endif
    // Empty and oversized files still go through the decoder for diagnostics.
    file->available = file->view != NULL || file->size == 0 || file->size > limit;
    return file;
}

MOONBIT_FFI_EXPORT int wasmoon_code_file_available(code_file_t *file) {
    return file->available;
}

MOONBIT_FFI_EXPORT int64_t wasmoon_code_file_size(code_file_t *file) {
    return file->size;
}

MOONBIT_FFI_EXPORT moonbit_bytes_t wasmoon_code_file_read(code_file_t *file, int offset, int size) {
    if (!file->view || offset < 0 || size < 0 || offset > file->size - size)
        return moonbit_make_bytes(0, 0);
    moonbit_bytes_t result = moonbit_make_bytes_raw(size);
    memcpy(result, (uint8_t *)file->view + offset, size);
    return result;
}

MOONBIT_FFI_EXPORT void *wasmoon_stage_code_file(code_file_t *file, int offset, int size, int code_bytes) {
    if (!file->view || offset < 0 || size <= 0 || offset != file->size - size ||
        code_bytes < 0 || code_bytes > size || !wasmoon_native_allocation_allowed()) return NULL;
#ifdef _WIN32
    void *ptr = MapViewOfFile(file->mapping, FILE_MAP_COPY | FILE_MAP_EXECUTE, 0, offset, size);
    DWORD old;
    if (ptr && !VirtualProtect(ptr, size, PAGE_WRITECOPY, &old)) {
        UnmapViewOfFile(ptr);
        ptr = NULL;
    }
#else
    void *ptr = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE, file->fd, offset);
    if (ptr == MAP_FAILED) ptr = NULL;
#endif
    if (!ptr) return NULL;
    atomic_fetch_add_explicit(&live_mappings, 1, memory_order_relaxed);
    managed_exec_code_t *code = make_managed_exec_code((int64_t)ptr, size, 0, 1);
    if (code) code->code_bytes = code_bytes;
    return code;
}

MOONBIT_FFI_EXPORT uint32_t wasmoon_code_file_word(code_file_t *file, int offset) {
    uint32_t word;
    if (!file->view || offset < 0 || offset > file->size - 4) return 0;
    memcpy(&word, (uint8_t *)file->view + offset, sizeof(word));
    return word;
}

MOONBIT_FFI_EXPORT int wasmoon_patch_code_file(managed_exec_code_t *code, int offset, int64_t value, int size) {
    if (!code || !code->ptr || !code->mapped || code->finalized ||
        size <= 0 || size > 8 || offset < 0 || offset > code->size - size) return 0;
    memcpy((uint8_t *)code->ptr + offset, &value, (size_t)size);
    return 1;
}

MOONBIT_FFI_EXPORT int wasmoon_seal_code_file(managed_exec_code_t *code) {
    if (!code || !code->ptr || !code->mapped || code->finalized) return 0;
    void *ptr = (void *)code->ptr;
#ifdef _WIN32
    DWORD old;
    if (!VirtualProtect(ptr, code->size, PAGE_EXECUTE_READ, &old) ||
        !FlushInstructionCache(GetCurrentProcess(), ptr, code->size)) return 0;
#else
    if (mprotect(ptr, code->size, PROT_READ | PROT_EXEC)) return 0;
#if defined(__APPLE__)
    sys_icache_invalidate(ptr, code->size);
#elif defined(__aarch64__)
    __builtin___clear_cache(ptr, (char *)ptr + code->size);
#endif
#endif
    code->finalized = 1;
    return 1;
}

MOONBIT_FFI_EXPORT void *wasmoon_jit_alloc_exec_managed(moonbit_bytes_t code, int size) {
    if (size <= 0 || !code || size > Moonbit_array_length(code)) {
        return NULL;
    }

    int64_t ptr = alloc_exec_internal(size, NULL);
    if (ptr == 0) {
        return NULL;
    }

    int result = copy_code_internal(ptr, 0, code, size);
    if (result != 0) {
        free_exec_internal(ptr, size, 0);
        return NULL;
    }

    return make_managed_exec_code(ptr, size, 1, 0);
}

MOONBIT_FFI_EXPORT void *wasmoon_jit_stage_exec_managed(int size, int code_bytes, uint32_t offset_hint) {
    if (code_bytes == -1) code_bytes = size;
    if (size <= 0 || code_bytes < 0 || code_bytes > size) return NULL;
    int64_t ptr = alloc_exec_internal(size, &offset_hint);
    if (ptr == 0) return NULL;
    managed_exec_code_t *code = make_managed_exec_code(ptr, size, 0, 0);
    if (code) {
        code->code_bytes = code_bytes;
        code->offset = offset_hint;
    }
    return code;
}

MOONBIT_FFI_EXPORT int wasmoon_jit_finalize_exec_managed(
    void *exec_code,
    moonbit_bytes_t code,
    int size
) {
    if (!exec_code || !code || size > Moonbit_array_length(code)) return -1;
    managed_exec_code_t *payload = (managed_exec_code_t *)exec_code;
    if (payload->ptr == 0 || payload->mapped || payload->finalized || size != payload->size) return -1;
    if (copy_code_internal(payload->ptr, payload->offset, code, size) != 0) return -1;
    payload->finalized = 1;
    return 0;
}

MOONBIT_FFI_EXPORT int wasmoon_jit_release_exec_managed(void *exec_code) {
    if (!exec_code) return -1;
    managed_exec_code_t *payload = (managed_exec_code_t *)exec_code;
    if (payload->ptr == 0) return 0;
    if (free_exec_internal(payload->ptr, payload->size, payload->mapped) != 0) return -1;
    payload->ptr = 0;
    payload->size = 0;
    payload->finalized = 0;
    if (payload->reservation) { moonbit_decref(payload->reservation); payload->reservation = NULL; }
    return 0;
}

MOONBIT_FFI_EXPORT int64_t wasmoon_jit_exec_code_ptr(void *exec_code) {
    if (!exec_code) return 0;
    managed_exec_code_t *code = exec_code;
    return code->ptr ? code->ptr + code->offset : 0;
}

MOONBIT_FFI_EXPORT int wasmoon_jit_exec_mapping_count(void) {
    return atomic_load_explicit(&live_mappings, memory_order_relaxed);
}

MOONBIT_FFI_EXPORT int32_t wasmoon_exec_bind_reservation(void *object, wasmoon_reservation_t *reservation) {
    managed_exec_code_t *code = object;
    if (!code || !code->ptr || code->reservation || !wasmoon_reservation_valid(reservation) || reservation->amount != code->code_bytes) return 0;
    moonbit_incref(reservation);
    code->reservation = reservation;
    return 1;
}

// ============ Shared Executable Slab Arena (Lazy Tiered Compilation) ============

#define EXEC_ARENA_INLINE_SLABS 8

typedef struct {
    int64_t ptr;
    int32_t capacity;
    int32_t used;
} exec_slab_t;

typedef struct {
    exec_slab_t inline_slabs[EXEC_ARENA_INLINE_SLABS];
    exec_slab_t *slabs;
    int32_t count;
    int32_t cap;
    int32_t staged_slab_idx;
    int32_t staged_prev_used;
    int32_t staged_offset;
    int32_t staged_size;
    int32_t staged_new_slab;
    wasmoon_reservation_t *reservation;
} managed_exec_arena_t;

static void arena_abort_stage_internal(managed_exec_arena_t *arena) {
    if (!arena || arena->staged_slab_idx < 0) return;
    if (arena->staged_new_slab && arena->count > 0) {
        exec_slab_t *slab = &arena->slabs[arena->count - 1];
        if (slab->ptr != 0) {
            free_exec_internal(slab->ptr, slab->capacity, 0);
            slab->ptr = 0;
        }
        arena->count--;
    } else if (arena->staged_slab_idx < arena->count) {
        arena->slabs[arena->staged_slab_idx].used = arena->staged_prev_used;
    }
    arena->staged_slab_idx = -1;
}

static void arena_release_internal(managed_exec_arena_t *arena) {
    if (!arena) return;
    arena_abort_stage_internal(arena);
    for (int32_t i = 0; i < arena->count; ++i) {
        if (arena->slabs[i].ptr != 0) {
            free_exec_internal(arena->slabs[i].ptr, arena->slabs[i].capacity, 0);
            arena->slabs[i].ptr = 0;
        }
    }
    arena->count = 0;
    if (arena->slabs && arena->slabs != arena->inline_slabs) {
        free(arena->slabs);
        arena->slabs = arena->inline_slabs;
        arena->cap = EXEC_ARENA_INLINE_SLABS;
    }
    if (arena->reservation) {
        wasmoon_reservation_close(arena->reservation);
        moonbit_decref(arena->reservation);
        arena->reservation = NULL;
    }
}

static void finalize_exec_arena(void *object) {
    arena_release_internal((managed_exec_arena_t *)object);
}

MOONBIT_FFI_EXPORT void *wasmoon_exec_arena_new(void) {
    managed_exec_arena_t *arena = (managed_exec_arena_t *)moonbit_make_external_object(
        finalize_exec_arena,
        sizeof(managed_exec_arena_t)
    );
    if (!arena) return NULL;
    memset(arena, 0, sizeof(*arena));
    arena->slabs = arena->inline_slabs;
    arena->cap = EXEC_ARENA_INLINE_SLABS;
    arena->staged_slab_idx = -1;
    return arena;
}

MOONBIT_FFI_EXPORT void wasmoon_exec_arena_bind_reservation(
    void *object,
    wasmoon_reservation_t *reservation
) {
    managed_exec_arena_t *arena = (managed_exec_arena_t *)object;
    if (!arena) return;
    if (arena->reservation == reservation) return;
    if (reservation) moonbit_incref(reservation);
    if (arena->reservation) moonbit_decref(arena->reservation);
    arena->reservation = reservation;
}

static size_t arena_desired_slab_bytes(int32_t slab_index) {
#if defined(__APPLE__)
    switch (slab_index) {
        case 0: return 64u * 1024u;
        case 1: return 256u * 1024u;
        case 2: return 1024u * 1024u;
        default: return 2u * 1024u * 1024u;
    }
#else
    // Non-MAP_JIT hosts reserve PROT_NONE / MEM_RESERVE virtual slabs and
    // commit page-aligned bodies individually so published RX pages are never
    // toggled back to RW and unused virtual tail pages consume zero RSS.
    switch (slab_index) {
        case 0: return 256u * 1024u;
        case 1: return 1024u * 1024u;
        case 2: return 4u * 1024u * 1024u;
        default: return 8u * 1024u * 1024u;
    }
#endif
}

static size_t arena_step_alignment(size_t page_size) {
#if defined(__APPLE__)
    (void)page_size;
    return 16u;
#else
    return page_size;
#endif
}

static int64_t alloc_arena_slab_internal(size_t alloc_size) {
#if defined(__APPLE__)
    return alloc_exec_internal((int)alloc_size, NULL);
#elif defined(_WIN32)
    if (!wasmoon_native_allocation_allowed()) return 0;
    void *ptr = VirtualAlloc(NULL, alloc_size, MEM_RESERVE, PAGE_NOACCESS);
    if (!ptr) return 0;
    atomic_fetch_add_explicit(&live_mappings, 1, memory_order_relaxed);
    return (int64_t)ptr;
#else
    if (!wasmoon_native_allocation_allowed()) return 0;
    void *hint = (void *)atomic_load_explicit(&next_exec_hint, memory_order_relaxed);
    void *ptr = mmap(hint, alloc_size, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (ptr == MAP_FAILED && hint != NULL) {
        ptr = mmap(NULL, alloc_size, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    }
    if (ptr == MAP_FAILED || !ptr) return 0;
    atomic_fetch_add_explicit(&live_mappings, 1, memory_order_relaxed);
    atomic_store_explicit(&next_exec_hint, (uintptr_t)ptr + alloc_size, memory_order_relaxed);
    return (int64_t)ptr;
#endif
}

MOONBIT_FFI_EXPORT int64_t wasmoon_exec_arena_stage(void *object, int32_t size) {
    managed_exec_arena_t *arena = (managed_exec_arena_t *)object;
    if (!arena || size <= 0 || arena->staged_slab_idx >= 0) return 0;

    size_t page_size = get_page_size();
    if (!page_size) return 0;
    int64_t step_align = (int64_t)arena_step_alignment(page_size);

    if (arena->count > 0) {
        exec_slab_t *last = &arena->slabs[arena->count - 1];
        int64_t aligned = ((int64_t)last->used + (step_align - 1)) & ~(step_align - 1);
        if (aligned + (int64_t)size <= (int64_t)last->capacity) {
            if (!wasmoon_native_allocation_allowed()) return 0;
            arena->staged_slab_idx = arena->count - 1;
            arena->staged_prev_used = last->used;
            arena->staged_offset = (int32_t)aligned;
            arena->staged_size = size;
            arena->staged_new_slab = 0;
            return last->ptr + aligned;
        }
    }

    size_t desired = arena_desired_slab_bytes(arena->count);
    size_t target = (size_t)size > desired ? (size_t)size : desired;
    if (target > (size_t)INT32_MAX - (page_size - 1)) return 0;
    size_t alloc_size = (target + page_size - 1) & ~(page_size - 1);
    if (alloc_size > (size_t)INT32_MAX) return 0;

    if (arena->count == arena->cap) {
        int32_t new_cap = arena->cap * 2;
        exec_slab_t *grown = (exec_slab_t *)wasmoon_native_malloc((size_t)new_cap * sizeof(exec_slab_t));
        if (!grown) return 0;
        memcpy(grown, arena->slabs, (size_t)arena->count * sizeof(exec_slab_t));
        if (arena->slabs != arena->inline_slabs) free(arena->slabs);
        arena->slabs = grown;
        arena->cap = new_cap;
    }

    int64_t ptr = alloc_arena_slab_internal(alloc_size);
    if (ptr == 0) return 0;

    int32_t idx = arena->count++;
    arena->slabs[idx].ptr = ptr;
    arena->slabs[idx].capacity = (int32_t)alloc_size;
    arena->slabs[idx].used = 0;
    arena->staged_slab_idx = idx;
    arena->staged_prev_used = 0;
    arena->staged_offset = 0;
    arena->staged_size = size;
    arena->staged_new_slab = 1;
    return ptr;
}

MOONBIT_FFI_EXPORT void wasmoon_exec_arena_abort_stage(void *object) {
    arena_abort_stage_internal((managed_exec_arena_t *)object);
}

MOONBIT_FFI_EXPORT int32_t wasmoon_exec_arena_commit(
    void *object,
    moonbit_bytes_t code,
    int32_t size,
    int64_t *out_meta
) {
    managed_exec_arena_t *arena = (managed_exec_arena_t *)object;
    if (!arena || !code || !out_meta || arena->staged_slab_idx < 0 ||
        size <= 0 || size != arena->staged_size ||
        size > Moonbit_array_length(code) || Moonbit_array_length(out_meta) < 4) {
        return -1;
    }
    exec_slab_t *slab = &arena->slabs[arena->staged_slab_idx];
    uint8_t *dst = (uint8_t *)slab->ptr + arena->staged_offset;

#if defined(__APPLE__)
    uint8_t *write_start = (uint8_t *)slab->ptr + arena->staged_prev_used;
    int32_t gap = arena->staged_offset - arena->staged_prev_used;
    pthread_jit_write_protect_np(0);
    if (gap > 0) memset(write_start, 0, (size_t)gap);
    memcpy(dst, code, (size_t)size);
    pthread_jit_write_protect_np(1);
    sys_icache_invalidate(dst, (size_t)size);
#elif defined(_WIN32)
    size_t page_size = get_page_size();
    if (!page_size) return -1;
    uintptr_t p_lo = (uintptr_t)dst;
    uintptr_t p_hi = ((uintptr_t)(dst + size) + page_size - 1) & ~(page_size - 1);
    size_t span = p_hi - p_lo;
    if (!VirtualAlloc((void *)p_lo, span, MEM_COMMIT, PAGE_READWRITE)) return -1;
    memcpy(dst, code, (size_t)size);
    DWORD old_prot = 0;
    if (!VirtualProtect((void *)p_lo, span, PAGE_EXECUTE_READ, &old_prot) ||
        !FlushInstructionCache(GetCurrentProcess(), dst, (SIZE_T)size)) {
        VirtualFree((void *)p_lo, span, MEM_DECOMMIT);
        return -1;
    }
#else
    size_t page_size = get_page_size();
    if (!page_size) return -1;
    uintptr_t p_lo = (uintptr_t)dst;
    uintptr_t p_hi = ((uintptr_t)(dst + size) + page_size - 1) & ~(page_size - 1);
    size_t span = p_hi - p_lo;
    if (mprotect((void *)p_lo, span, PROT_READ | PROT_WRITE) != 0) return -1;
    memcpy(dst, code, (size_t)size);
    if (mprotect((void *)p_lo, span, PROT_READ | PROT_EXEC) != 0) {
        (void)mprotect((void *)p_lo, span, PROT_NONE);
        return -1;
    }
#if defined(__aarch64__)
    __builtin___clear_cache((char *)dst, (char *)dst + size);
#endif
#endif

    int32_t prev_used = arena->staged_prev_used;
    int32_t was_new_slab = arena->staged_new_slab;
    slab->used = arena->staged_offset + size;
    arena->staged_slab_idx = -1;

    out_meta[0] = slab->ptr;
    out_meta[1] = slab->ptr + (int64_t)slab->used;
    out_meta[2] = (int64_t)was_new_slab;
    out_meta[3] = (int64_t)prev_used;
    return 0;
}

MOONBIT_FFI_EXPORT void wasmoon_exec_arena_rollback_committed(
    void *object,
    int32_t prev_used,
    int32_t was_new_slab
) {
    managed_exec_arena_t *arena = (managed_exec_arena_t *)object;
    if (!arena || arena->count <= 0) return;
    if (was_new_slab) {
        exec_slab_t *slab = &arena->slabs[arena->count - 1];
        if (slab->ptr != 0) {
            free_exec_internal(slab->ptr, slab->capacity, 0);
            slab->ptr = 0;
        }
        arena->count--;
    } else {
        exec_slab_t *slab = &arena->slabs[arena->count - 1];
        if (prev_used >= 0 && prev_used < slab->used) {
#if defined(_WIN32)
            size_t page_size = get_page_size();
            if (page_size) {
                uintptr_t p_lo = ((uintptr_t)slab->ptr + (uintptr_t)prev_used + page_size - 1) & ~(page_size - 1);
                uintptr_t p_hi = ((uintptr_t)slab->ptr + (uintptr_t)slab->used + page_size - 1) & ~(page_size - 1);
                if (p_hi > p_lo) {
                    (void)VirtualFree((void *)p_lo, p_hi - p_lo, MEM_DECOMMIT);
                }
            }
#elif !defined(__APPLE__)
            size_t page_size = get_page_size();
            if (page_size) {
                uintptr_t p_lo = ((uintptr_t)slab->ptr + (uintptr_t)prev_used + page_size - 1) & ~(page_size - 1);
                uintptr_t p_hi = ((uintptr_t)slab->ptr + (uintptr_t)slab->used + page_size - 1) & ~(page_size - 1);
                if (p_hi > p_lo) {
                    (void)mprotect((void *)p_lo, p_hi - p_lo, PROT_NONE);
                }
            }
#endif
        }
        slab->used = prev_used;
    }
}

MOONBIT_FFI_EXPORT void wasmoon_exec_arena_release(void *object) {
    arena_release_internal((managed_exec_arena_t *)object);
}

// ============ Memory Read/Write Helpers ============

MOONBIT_FFI_EXPORT void wasmoon_jit_write_i64(int64_t addr, int64_t value) {
    if (addr == 0) return;
    memcpy((void *)addr, &value, sizeof(value));
}

MOONBIT_FFI_EXPORT int64_t wasmoon_jit_read_i64(int64_t addr) {
    if (addr != 0) {
        return *((int64_t *)addr);
    }
    return 0;
}
