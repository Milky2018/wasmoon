// Host operations used only by native tests.
#define _GNU_SOURCE
#include "moonbit.h"
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#ifdef _WIN32
#include <io.h>
#include <windows.h>
#include <winioctl.h>
#else
#include <sys/resource.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef __linux__
#include <linux/falloc.h>
#endif
#endif

static volatile sig_atomic_t received;
static void (*previous)(int);
static void record_term(int sig) { received = sig == SIGTERM; }

MOONBIT_FFI_EXPORT int wasmoon_test_watch_term(void) {
  received = 0;
  previous = signal(SIGTERM, record_term);
  return previous != SIG_ERR;
}

MOONBIT_FFI_EXPORT int wasmoon_test_term_received(void) { return received; }

MOONBIT_FFI_EXPORT void wasmoon_test_restore_term(void) {
  signal(SIGTERM, previous);
}

MOONBIT_FFI_EXPORT int wasmoon_test_high_fd(int fd) {
#ifdef _WIN32
  (void)fd;
  return -2;
#else
  struct rlimit limit;
  if (getrlimit(RLIMIT_NOFILE, &limit) < 0) return -1;
  if (limit.rlim_cur <= 2048) return -2;
  return fcntl(fd, F_DUPFD, 2048);
#endif
}

MOONBIT_FFI_EXPORT int wasmoon_test_punch_hole(int fd) {
#ifdef _WIN32
  HANDLE handle = (HANDLE)_get_osfhandle(fd);
  FILE_ZERO_DATA_INFORMATION range = {0};
  range.BeyondFinalZero.QuadPart = 65536;
  DWORD n;
  return DeviceIoControl(handle, FSCTL_SET_SPARSE, NULL, 0, NULL, 0, &n, NULL)
      && DeviceIoControl(handle, FSCTL_SET_ZERO_DATA, &range, sizeof(range),
                         NULL, 0, &n, NULL) && FlushFileBuffers(handle);
#elif defined(__APPLE__)
  fpunchhole_t range = {0};
  range.fp_length = 65536;
  return fcntl(fd, F_PUNCHHOLE, &range) == 0 && fsync(fd) == 0;
#elif defined(__linux__)
  return fallocate(fd, FALLOC_FL_PUNCH_HOLE | FALLOC_FL_KEEP_SIZE, 0, 65536) == 0
      && fsync(fd) == 0;
#else
  (void)fd;
  return 0;
#endif
}

MOONBIT_FFI_EXPORT int64_t wasmoon_test_allocated_bytes(int fd) {
#ifdef _WIN32
  HANDLE handle = (HANDLE)_get_osfhandle(fd);
  FILE_COMPRESSION_INFO info;
  if (!GetFileInformationByHandleEx(handle, FileCompressionInfo, &info, sizeof(info)))
    return -1;
  return info.CompressedFileSize.QuadPart;
#else
  struct stat info;
  return fstat(fd, &info) == 0 ? (int64_t)info.st_blocks * 512 : -1;
#endif
}
