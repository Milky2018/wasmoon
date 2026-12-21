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

static size_t round_up_to_page(size_t size) {
    size_t page_size = get_page_size();
    if (!page_size || size > SIZE_MAX - (page_size - 1)) return 0;
    return (size + page_size - 1) & ~(page_size - 1);
}

// ============ Executable Memory Allocation ============

static int64_t alloc_exec_internal(int size) {
    if (size <= 0 || !wasmoon_native_allocation_allowed()) {
        return 0;
    }
    size_t alloc_size = round_up_to_page((size_t)size);
    if (!alloc_size) return 0;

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

static int seal_exec_internal(void *ptr, int size) {
#ifdef _WIN32
    DWORD ignored = 0;
    if (!VirtualProtect(ptr, (size_t)size, PAGE_EXECUTE_READ, &ignored)) {
        return -1;
    }
#elif defined(__APPLE__)
    // Re-enable write protection for JIT pages.
    pthread_jit_write_protect_np(1);
#else
    // Change permissions from WRITE to EXEC.
    if (mprotect(ptr, (size_t)size, PROT_READ | PROT_EXEC) != 0) {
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

static int copy_code_internal(int64_t dest, const uint8_t *src, int size) {
    void *ptr = (void *)dest;
    if (!ptr || !src || size <= 0) return -1;
#ifdef __APPLE__
    pthread_jit_write_protect_np(0);
#endif
    memcpy(ptr, src, (size_t)size);
    return seal_exec_internal(ptr, size);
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
    int64_t ptr;
    int32_t size;
    int32_t finalized;
    int32_t code_bytes; // Logical code size, excluding inter-function alignment.
    int mapped;
    wasmoon_reservation_t *reservation;
} managed_exec_code_t;

// Nova's resolver runs on the owning Store thread with guest execution
// parked. Only change existing direct branches to the expected entry. A
// veneer or an out-of-range target can keep using the stable stub.
MOONBIT_FFI_EXPORT void wasmoon_retarget_nova_calls(managed_exec_code_t *code,
        const int32_t *offsets, int64_t stub, int64_t body) {
    if (!code || !code->ptr || !code->finalized || code->mapped ||
        !offsets || stub <= 0 || body <= 0) return;
    uint8_t *base = (uint8_t *)code->ptr;
    int writable = 0;
    int count = Moonbit_array_length(offsets);
    for (int i = 0; i < count; ++i) {
        int at = offsets[i];
        if (at < 0 || at > code->size - 4) continue;
        uint32_t word;
        memcpy(&word, base + at, sizeof(word));
#if defined(__aarch64__) || defined(_M_ARM64)
        if ((at & 3) || (word & 0x7c000000u) != 0x14000000u) continue;
        int64_t pc = code->ptr + at;
        int64_t old_delta = stub - pc, delta = body - pc;
        if ((old_delta & 3) || (delta & 3) ||
            old_delta < -134217728 || old_delta >= 134217728 ||
            delta < -134217728 || delta >= 134217728 ||
            (word & 0x03ffffffu) != ((uint32_t)(old_delta / 4) & 0x03ffffffu)) continue;
        word = (word & 0xfc000000u) | ((uint32_t)(delta / 4) & 0x03ffffffu);
#elif defined(__x86_64__) || defined(_M_X64)
        if (!at || (base[at - 1] != 0xe8 && base[at - 1] != 0xe9)) continue;
        int64_t pc = code->ptr + at + 4;
        int64_t delta = body - pc;
        if (stub - pc != (int32_t)word || delta < INT32_MIN || delta > INT32_MAX) continue;
        word = (uint32_t)delta;
#else
        continue;
#endif
        if (!writable) {
#ifdef _WIN32
            DWORD old;
            if (!VirtualProtect(base, code->size, PAGE_READWRITE, &old)) return;
#elif defined(__APPLE__)
            pthread_jit_write_protect_np(0);
#else
            if (mprotect(base, code->size, PROT_READ | PROT_WRITE)) return;
#endif
            writable = 1;
        }
        memcpy(base + at, &word, sizeof(word));
    }
    // A parked activation may return into this mapping. Never resume guest
    // execution with a non-executable page or an incoherent instruction cache.
    if (writable && seal_exec_internal(base, code->size)) abort();
}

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

    int64_t ptr = alloc_exec_internal(size);
    if (ptr == 0) {
        return NULL;
    }

    int result = copy_code_internal(ptr, code, size);
    if (result != 0) {
        free_exec_internal(ptr, size, 0);
        return NULL;
    }

    return make_managed_exec_code(ptr, size, 1, 0);
}

MOONBIT_FFI_EXPORT void *wasmoon_jit_stage_exec_managed(int size, int code_bytes) {
    if (code_bytes == -1) code_bytes = size;
    if (size <= 0 || code_bytes < 0 || code_bytes > size) return NULL;
    int64_t ptr = alloc_exec_internal(size);
    if (ptr == 0) return NULL;
    managed_exec_code_t *code = make_managed_exec_code(ptr, size, 0, 0);
    if (code) code->code_bytes = code_bytes;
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
    if (copy_code_internal(payload->ptr, code, size) != 0) return -1;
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
    return ((managed_exec_code_t *)exec_code)->ptr;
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
