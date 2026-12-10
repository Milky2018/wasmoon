#include <stdint.h>
#include <errno.h>
#include <signal.h>
#include "moonbit.h"
#ifdef _WIN32
#include "../windows_io.h"
#if defined(_M_X64) || defined(__x86_64__) || defined(_M_IX86) || defined(__i386__)
#include <intrin.h>
#define WASMOON_WIN_X86_TSC 1
#endif
#else
#include <time.h>
#include <unistd.h>
#include <sched.h>
#endif

#ifdef WASMOON_WIN_X86_TSC
#define WASMOON_MIN_TSC_HZ 100000000ULL
#define WASMOON_MAX_TSC_HZ 16000000000ULL

static INIT_ONCE wasmoon_tsc_init_once = INIT_ONCE_STATIC_INIT;
static uint64_t wasmoon_tsc_hz = 0;

static int wasmoon_has_constant_tsc(void) {
  int regs[4] = {0, 0, 0, 0};
  __cpuid(regs, 0);
  if (regs[0] < 1) return 0;
  __cpuid(regs, 1);
  int in_vm = (((uint32_t)regs[2]) & 0x80000000u) != 0;

  __cpuid(regs, (int)0x80000000u);
  if ((uint32_t)regs[0] >= 0x80000007u) {
    __cpuid(regs, (int)0x80000007u);
    if ((((uint32_t)regs[3]) & (1u << 8)) != 0) return 1;
  }

  // Hyper-V (including Windows 11 VBS/WSL2 hosts and Azure VMs) hides
  // architectural CPUID.80000007H:EDX[8] even on invariant-TSC silicon.
  if (in_vm) {
    int hv[4] = {0, 0, 0, 0};
    __cpuid(hv, 0x40000000);
    if (hv[1] == 0x7263694D && hv[2] == 0x666F736F && hv[3] == 0x76482074) {
      return 1;
    }
  }
  return 0;
}

static uint64_t wasmoon_cpuid_tsc_hz(void) {
  int regs[4] = {0, 0, 0, 0};
  __cpuid(regs, 0);
  if (regs[0] >= 0x15) {
    __cpuid(regs, 0x15);
    uint32_t denom = (uint32_t)regs[0];
    uint32_t numer = (uint32_t)regs[1];
    uint32_t crystal_hz = (uint32_t)regs[2];
    if (denom != 0 && numer != 0 && crystal_hz != 0) {
      return ((uint64_t)crystal_hz * (uint64_t)numer) / (uint64_t)denom;
    }
  }
  return 0;
}

static int wasmoon_sample_qpc_tsc(uint64_t max_gap, uint64_t *qpc_out, uint64_t *tsc_out) {
  for (int attempt = 0; attempt < 16; attempt++) {
    LARGE_INTEGER before, after;
    if (!QueryPerformanceCounter(&before)) return 0;
    _mm_lfence();
    uint64_t tsc = __rdtsc();
    _mm_lfence();
    if (!QueryPerformanceCounter(&after)) return 0;
    if (before.QuadPart < 0 || after.QuadPart < before.QuadPart) continue;
    uint64_t gap = (uint64_t)(after.QuadPart - before.QuadPart);
    if (gap <= max_gap) {
      *qpc_out = (uint64_t)before.QuadPart + (gap >> 1);
      *tsc_out = tsc;
      return 1;
    }
  }
  return 0;
}

static uint64_t wasmoon_calibrate_tsc_hz(void) {
  LARGE_INTEGER freq_li;
  if (!QueryPerformanceFrequency(&freq_li) || freq_li.QuadPart <= 0) return 0;
  uint64_t qpc_freq = (uint64_t)freq_li.QuadPart;
  // Require < ~2 us gap between QPC and RDTSC so preemption cannot skew an endpoint.
  uint64_t max_gap = qpc_freq / 500000ULL + 2ULL;
  // Spin ~2 ms once per process on first CPU-clock query (~0.005% error at 10 MHz QPC).
  uint64_t target_delta = qpc_freq / 500ULL;
  if (target_delta == 0) target_delta = 1;

  for (int round = 0; round < 4; round++) {
    uint64_t qpc0 = 0, tsc0 = 0, qpc1 = 0, tsc1 = 0;
    if (!wasmoon_sample_qpc_tsc(max_gap, &qpc0, &tsc0)) continue;
    LARGE_INTEGER now;
    do {
      _mm_pause();
      if (!QueryPerformanceCounter(&now) || now.QuadPart < 0) return 0;
    } while ((uint64_t)now.QuadPart >= qpc0 &&
             (uint64_t)now.QuadPart - qpc0 < target_delta);
    if (!wasmoon_sample_qpc_tsc(max_gap, &qpc1, &tsc1)) continue;
    if (qpc1 <= qpc0 || tsc1 <= tsc0) continue;
    uint64_t qpc_delta = qpc1 - qpc0;
    if (qpc_delta > qpc_freq) continue;
    uint64_t tsc_delta = tsc1 - tsc0;
    return (tsc_delta / qpc_delta) * qpc_freq +
           ((tsc_delta % qpc_delta) * qpc_freq) / qpc_delta;
  }
  return 0;
}

static BOOL CALLBACK wasmoon_init_tsc_once(PINIT_ONCE once, PVOID param, PVOID *ctx) {
  (void)once;
  (void)param;
  (void)ctx;
  if (!wasmoon_has_constant_tsc()) return TRUE;
  uint64_t hz = wasmoon_cpuid_tsc_hz();
  if (hz < WASMOON_MIN_TSC_HZ || hz > WASMOON_MAX_TSC_HZ) {
    hz = wasmoon_calibrate_tsc_hz();
  }
  if (hz >= WASMOON_MIN_TSC_HZ && hz <= WASMOON_MAX_TSC_HZ) {
    wasmoon_tsc_hz = hz;
  }
  return TRUE;
}

static uint64_t wasmoon_get_tsc_hz(void) {
  InitOnceExecuteOnce(&wasmoon_tsc_init_once, wasmoon_init_tsc_once, NULL, NULL);
  return wasmoon_tsc_hz;
}
#endif

MOONBIT_FFI_EXPORT int64_t wasmoon_wasi_cpu_clock(int thread, int resolution) {
#ifdef _WIN32
#ifdef WASMOON_WIN_X86_TSC
  uint64_t tsc_hz = wasmoon_get_tsc_hz();
  if (tsc_hz != 0) {
    if (resolution) {
      uint64_t res = 1000000000ULL / tsc_hz;
      return (int64_t)(res > 0 ? res : 1);
    }
    ULONG64 cycles = 0;
    BOOL ok;
    if (thread) {
      ok = QueryThreadCycleTime(GetCurrentThread(), &cycles);
    } else {
      // PsQueryTotalCycleTimeProcess sums stored KTHREAD->CycleTime fields
      // without flushing the calling thread's active on-CPU slice; querying
      // QueryThreadCycleTime first commits the live RDTSC delta in the kernel.
      ULONG64 thread_cycles = 0;
      ok = QueryThreadCycleTime(GetCurrentThread(), &thread_cycles) &&
           QueryProcessCycleTime(GetCurrentProcess(), &cycles);
      if (ok && cycles < thread_cycles) cycles = thread_cycles;
    }
    if (!ok) { wasmoon_windows_error(GetLastError()); return -1; }
    // tsc_hz <= 16e9 ensures (cycles % tsc_hz) * 1e9 <= 1.6e19 < UINT64_MAX.
    uint64_t ns = (cycles / tsc_hz) * 1000000000ULL +
                  ((cycles % tsc_hz) * 1000000000ULL) / tsc_hz;
    return (int64_t)ns;
  }
#endif
  if (resolution) {
    DWORD adjustment, increment; BOOL disabled;
    if (!GetSystemTimeAdjustment(&adjustment, &increment, &disabled)) {
      wasmoon_windows_error(GetLastError()); return -1;
    }
    return (int64_t)increment * 100;
  }
  FILETIME created, exited, kernel, user;
  BOOL ok = thread ? GetThreadTimes(GetCurrentThread(), &created, &exited, &kernel, &user)
                   : GetProcessTimes(GetCurrentProcess(), &created, &exited, &kernel, &user);
  if (!ok) { wasmoon_windows_error(GetLastError()); return -1; }
  uint64_t ticks = (((uint64_t)kernel.dwHighDateTime << 32) | kernel.dwLowDateTime)
                 + (((uint64_t)user.dwHighDateTime << 32) | user.dwLowDateTime);
  return (int64_t)(ticks * 100);
#else
  struct timespec value;
  clockid_t id = thread ? CLOCK_THREAD_CPUTIME_ID : CLOCK_PROCESS_CPUTIME_ID;
  int result = resolution ? clock_getres(id, &value) : clock_gettime(id, &value);
  return result ? -1 : (int64_t)value.tv_sec * 1000000000 + value.tv_nsec;
#endif
}

MOONBIT_FFI_EXPORT int wasmoon_wasi_yield(void) {
#ifdef _WIN32
  // FALSE means there was no runnable thread, not an error.
  SwitchToThread(); return 0;
#else
  return sched_yield();
#endif
}

MOONBIT_FFI_EXPORT int wasmoon_wasi_raise_signal(int signal) {
  int native;
  switch (signal) {
    case 0: return 0;
    case 2: native = SIGINT; break;
    case 4: native = SIGILL; break;
    case 6: native = SIGABRT; break;
    case 8: native = SIGFPE; break;
    case 11: native = SIGSEGV; break;
    case 15: native = SIGTERM; break;
#ifndef _WIN32
    case 1: native = SIGHUP; break;
    case 3: native = SIGQUIT; break;
    case 5: native = SIGTRAP; break;
    case 7: native = SIGBUS; break;
    case 9: native = SIGKILL; break;
    case 10: native = SIGUSR1; break;
    case 12: native = SIGUSR2; break;
    case 13: native = SIGPIPE; break;
    case 14: native = SIGALRM; break;
    case 16: native = SIGCHLD; break;
    case 17: native = SIGCONT; break;
    case 18: native = SIGSTOP; break;
    case 19: native = SIGTSTP; break;
    case 20: native = SIGTTIN; break;
    case 21: native = SIGTTOU; break;
    case 22: native = SIGURG; break;
    case 23: native = SIGXCPU; break;
    case 24: native = SIGXFSZ; break;
    case 25: native = SIGVTALRM; break;
    case 26: native = SIGPROF; break;
    case 27: native = SIGWINCH; break;
#ifdef SIGPOLL
    case 28: native = SIGPOLL; break;
#elif defined(SIGIO)
    case 28: native = SIGIO; break;
#endif
#ifdef SIGPWR
    case 29: native = SIGPWR; break;
#endif
    case 30: native = SIGSYS; break;
#endif
    default: errno = signal >= 0 && signal <= 30 ? ENOTSUP : EINVAL; return -1;
  }
#ifdef _WIN32
  return raise(native);
#else
  return kill(getpid(), native);
#endif
}
