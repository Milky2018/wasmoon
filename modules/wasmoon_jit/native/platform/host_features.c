// Copyright 2025
#include <moonbit.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#if defined(_WIN32)
#include <windows.h>
#else
#include <stdio.h>
#endif
#if defined(__aarch64__) && defined(__APPLE__)
#include <sys/sysctl.h>
#elif defined(__aarch64__) && defined(__linux__)
#include <asm/hwcap.h>
#include <sys/auxv.h>
#endif

MOONBIT_FFI_EXPORT int32_t wasmoon_jit_host_target_arch(void) {
#if defined(__x86_64__) || defined(_M_X64)
    return 1;
#elif defined(__aarch64__) || defined(_M_ARM64)
    return 2;
#else
    return 0;
#endif
}

MOONBIT_FFI_EXPORT int32_t wasmoon_jit_host_operating_system_abi(void) {
#if defined(__APPLE__)
    return 1;
#elif defined(__linux__) && defined(__GLIBC__)
    return 2;
#elif defined(__linux__)
    return 3;
#elif defined(_WIN32)
    return 4;
#else
    return 0;
#endif
}

MOONBIT_FFI_EXPORT int32_t wasmoon_jit_host_has_aarch64_lse(void) {
#if defined(__aarch64__) && defined(__APPLE__)
    int supported = 0;
    size_t size = sizeof(supported);
    return sysctlbyname("hw.optional.arm.FEAT_LSE", &supported, &size, NULL, 0) == 0
        && size == sizeof(supported) && supported != 0;
#elif defined(__aarch64__) && defined(__linux__) && defined(HWCAP_ATOMICS)
    return (getauxval(AT_HWCAP) & HWCAP_ATOMICS) != 0;
#else
    return 0;
#endif
}

MOONBIT_FFI_EXPORT int32_t wasmoon_jit_atomic_replace_file(
    const uint8_t *from_utf8,
    int32_t from_len,
    const uint8_t *to_utf8,
    int32_t to_len
) {
    if (!from_utf8 || !to_utf8 || from_len <= 0 || to_len <= 0) {
        return 0;
    }
    if (memchr(from_utf8, '\0', (size_t)from_len) != NULL
        || memchr(to_utf8, '\0', (size_t)to_len) != NULL) {
        return 0;
    }
#if defined(_WIN32)
    int wfrom_len = MultiByteToWideChar(
        CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)from_utf8, from_len, NULL, 0);
    int wto_len = MultiByteToWideChar(
        CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)to_utf8, to_len, NULL, 0);
    if (wfrom_len <= 0 || wto_len <= 0) {
        return 0;
    }
    wchar_t *wfrom = (wchar_t *)malloc(((size_t)wfrom_len + 1) * sizeof(wchar_t));
    wchar_t *wto = (wchar_t *)malloc(((size_t)wto_len + 1) * sizeof(wchar_t));
    if (!wfrom || !wto) {
        free(wfrom);
        free(wto);
        return 0;
    }
    MultiByteToWideChar(CP_UTF8, 0, (const char *)from_utf8, from_len, wfrom, wfrom_len);
    wfrom[wfrom_len] = L'\0';
    MultiByteToWideChar(CP_UTF8, 0, (const char *)to_utf8, to_len, wto, wto_len);
    wto[wto_len] = L'\0';
    BOOL ok = MoveFileExW(wfrom, wto, MOVEFILE_REPLACE_EXISTING);
    free(wfrom);
    free(wto);
    return ok ? 1 : 0;
#else
    char *from_c = (char *)malloc((size_t)from_len + 1);
    char *to_c = (char *)malloc((size_t)to_len + 1);
    if (!from_c || !to_c) {
        free(from_c);
        free(to_c);
        return 0;
    }
    memcpy(from_c, from_utf8, (size_t)from_len);
    from_c[from_len] = '\0';
    memcpy(to_c, to_utf8, (size_t)to_len);
    to_c[to_len] = '\0';
    int rc = rename(from_c, to_c);
    free(from_c);
    free(to_c);
    return rc == 0 ? 1 : 0;
#endif
}
