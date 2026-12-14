// Copyright 2025
#include <moonbit.h>
#include <stdint.h>
#if defined(_MSC_VER) && !defined(__clang__) && defined(_M_X64)
#include <intrin.h>
#endif
#if defined(__aarch64__) && defined(__APPLE__)
#include <sys/sysctl.h>
#elif defined(__aarch64__) && defined(__linux__)
#include <asm/hwcap.h>
#include <sys/auxv.h>
#endif

#if defined(__x86_64__) || (defined(__clang__) && defined(_M_X64))
static inline void wasmoon_x64_cpuid_count(
    uint32_t leaf,
    uint32_t subleaf,
    uint32_t *eax,
    uint32_t *ebx,
    uint32_t *ecx,
    uint32_t *edx) {
    __asm__ volatile("cpuid"
                     : "=a"(*eax), "=b"(*ebx), "=c"(*ecx), "=d"(*edx)
                     : "a"(leaf), "c"(subleaf));
}

static inline uint32_t wasmoon_x64_xgetbv0_low(void) {
    uint32_t eax = 0;
    uint32_t edx = 0;
    __asm__ volatile(".byte 0x0f, 0x01, 0xd0" : "=a"(eax), "=d"(edx) : "c"(0));
    return eax;
}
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

// Optional x86-64 ISA feature bitmask:
//   bit 0 (1):  POPCNT
//   bit 1 (2):  LZCNT
//   bit 2 (4):  BMI1
//   bit 3 (8):  BMI2
//   bit 4 (16): AVX (with OS XSAVE XMM/YMM state enabled)
//   bit 5 (32): FMA3 (requires usable AVX state)
MOONBIT_FFI_EXPORT int32_t wasmoon_jit_host_x64_features(void) {
#if defined(_MSC_VER) && !defined(__clang__) && defined(_M_X64)
    int info[4] = {0, 0, 0, 0};
    int32_t mask = 0;
    __cpuid(info, 0);
    uint32_t max_basic = (uint32_t)info[0];
    if (max_basic >= 1u) {
        __cpuid(info, 1);
        uint32_t ecx = (uint32_t)info[2];
        if ((ecx & (1u << 23)) != 0u) {
            mask |= 1;
        }
        if ((ecx & (1u << 27)) != 0u && (ecx & (1u << 28)) != 0u) {
            uint64_t xcr0 = _xgetbv(0);
            if ((xcr0 & 0x6u) == 0x6u) {
                mask |= 16;
                if ((ecx & (1u << 12)) != 0u) {
                    mask |= 32;
                }
            }
        }
    }
    if (max_basic >= 7u) {
        __cpuidex(info, 7, 0);
        uint32_t ebx = (uint32_t)info[1];
        if ((ebx & (1u << 3)) != 0u) {
            mask |= 4;
        }
        if ((ebx & (1u << 8)) != 0u) {
            mask |= 8;
        }
    }
    __cpuid(info, (int)0x80000000u);
    uint32_t max_ext = (uint32_t)info[0];
    if (max_ext >= 0x80000001u) {
        __cpuid(info, (int)0x80000001u);
        uint32_t ecx = (uint32_t)info[2];
        if ((ecx & (1u << 5)) != 0u) {
            mask |= 2;
        }
    }
    return mask;
#elif defined(__x86_64__) || (defined(__clang__) && defined(_M_X64))
    uint32_t eax = 0, ebx = 0, ecx = 0, edx = 0;
    int32_t mask = 0;
    wasmoon_x64_cpuid_count(0u, 0u, &eax, &ebx, &ecx, &edx);
    uint32_t max_basic = eax;
    if (max_basic >= 1u) {
        wasmoon_x64_cpuid_count(1u, 0u, &eax, &ebx, &ecx, &edx);
        if ((ecx & (1u << 23)) != 0u) {
            mask |= 1;
        }
        if ((ecx & (1u << 27)) != 0u && (ecx & (1u << 28)) != 0u) {
            if ((wasmoon_x64_xgetbv0_low() & 0x6u) == 0x6u) {
                mask |= 16;
                if ((ecx & (1u << 12)) != 0u) {
                    mask |= 32;
                }
            }
        }
    }
    if (max_basic >= 7u) {
        wasmoon_x64_cpuid_count(7u, 0u, &eax, &ebx, &ecx, &edx);
        if ((ebx & (1u << 3)) != 0u) {
            mask |= 4;
        }
        if ((ebx & (1u << 8)) != 0u) {
            mask |= 8;
        }
    }
    wasmoon_x64_cpuid_count(0x80000000u, 0u, &eax, &ebx, &ecx, &edx);
    uint32_t max_ext = eax;
    if (max_ext >= 0x80000001u) {
        wasmoon_x64_cpuid_count(0x80000001u, 0u, &eax, &ebx, &ecx, &edx);
        if ((ecx & (1u << 5)) != 0u) {
            mask |= 2;
        }
    }
    return mask;
#else
    return 0;
#endif
}
