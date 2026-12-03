// Host observations that WASIp1 cannot expose to an allocation test guest.
#define _GNU_SOURCE
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#ifdef _WIN32
#include <io.h>
#include <windows.h>
#include <winioctl.h>
#define fileno _fileno
#else
#include <unistd.h>
#ifdef __linux__
#include <linux/falloc.h>
#endif
#endif

int wasmoon_wasi_allocate(int fd, int64_t offset, int64_t length);

static void check_ranges(void) {
  FILE *file = fopen("ranges", "w+b");
  assert(file && fwrite("keep", 1, 4, file) == 4 && fflush(file) == 0);
  int fd = fileno(file);
  assert(wasmoon_wasi_allocate(fd, 0, 0) == EINVAL);
  assert(wasmoon_wasi_allocate(fd, -1, 1) == EOVERFLOW);
  assert(wasmoon_wasi_allocate(fd, 0, -1) == EOVERFLOW);
  assert(wasmoon_wasi_allocate(fd, INT64_MAX, 1) == EOVERFLOW);
  assert(ftell(file) == 4);
  assert(wasmoon_wasi_allocate(fd, 4096, 4096) == 0 && ftell(file) == 4);
  assert(fseek(file, 0, SEEK_END) == 0 && ftell(file) == 8192);
  assert(wasmoon_wasi_allocate(fd, 0, 1) == 0 && ftell(file) == 8192);
  rewind(file);
  char buf[4];
  assert(fread(buf, 1, 4, file) == 4 && !memcmp(buf, "keep", 4));
  for (int i = 4; i < 8192; ++i)
    assert(fgetc(file) == 0);
  fclose(file);
  file = fopen("ranges", "rb");
  assert(file && wasmoon_wasi_allocate(fileno(file), 0, 16384) == EBADF);
  assert(fseek(file, 0, SEEK_END) == 0 && ftell(file) == 8192);
  fclose(file);
}

int main(int argc, char **argv) {
  assert(argc == 2);
  if (!strcmp(argv[1], "ranges")) {
    check_ranges();
    return 0;
  }
  if (!strcmp(argv[1], "punch")) {
    FILE *file = fopen("file", "r+b");
    assert(file);
#ifdef _WIN32
    HANDLE h = (HANDLE)_get_osfhandle(fileno(file));
    DWORD result;
    FILE_ZERO_DATA_INFORMATION range = {0};
    range.BeyondFinalZero.QuadPart = 65536;
    assert(
        DeviceIoControl(h, FSCTL_SET_SPARSE, NULL, 0, NULL, 0, &result, NULL));
    assert(DeviceIoControl(h, FSCTL_SET_ZERO_DATA, &range, sizeof(range), NULL,
                           0, &result, NULL));
    assert(FlushFileBuffers(h));
#elif defined(__APPLE__)
    fpunchhole_t range = {0};
    range.fp_length = 65536;
    assert(fcntl(fileno(file), F_PUNCHHOLE, &range) == 0);
    assert(fsync(fileno(file)) == 0);
#else
    assert(fallocate(fileno(file), FALLOC_FL_PUNCH_HOLE | FALLOC_FL_KEEP_SIZE,
                     0, 65536) == 0);
    assert(fsync(fileno(file)) == 0);
#endif
    fclose(file);
    return 0;
  }
  assert(!strcmp(argv[1], "size"));
#ifdef _WIN32
  DWORD high;
  SetLastError(NO_ERROR);
  DWORD low = GetCompressedFileSizeW(L"file", &high);
  assert(low != INVALID_FILE_SIZE || GetLastError() == NO_ERROR);
  printf("%llu\n", ((unsigned long long)high << 32) | low);
#else
  struct stat st;
  assert(stat("file", &st) == 0);
  printf("%lld\n", (long long)st.st_blocks * 512);
#endif
  return 0;
}
