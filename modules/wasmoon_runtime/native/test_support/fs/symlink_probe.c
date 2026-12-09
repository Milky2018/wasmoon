#include "moonbit.h"
#include <stdlib.h>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>
#include <string.h>

static volatile LONG wasmoon_test_symlink_probe_counter;

static moonbit_bytes_t format_probe_cleanup_error(const wchar_t *link,
                                                  DWORD error) {
  int utf8_len = WideCharToMultiByte(CP_UTF8, 0, link, -1, NULL, 0, NULL, NULL);
  char *utf8_path = utf8_len > 0 ? (char *)malloc((size_t)utf8_len) : NULL;
  if (utf8_path) {
    WideCharToMultiByte(CP_UTF8, 0, link, -1, utf8_path, utf8_len, NULL, NULL);
  }
  const char *display_path = utf8_path ? utf8_path : "<unknown>";
  const char *fmt =
      "failed to remove host symlink probe '%s' (GetLastError=%lu)";
  int msg_len = snprintf(NULL, 0, fmt, display_path, (unsigned long)error);
  if (msg_len <= 0) {
    free(utf8_path);
    const char *fallback = "failed to remove host symlink probe";
    size_t n = strlen(fallback);
    moonbit_bytes_t out = moonbit_make_bytes((int32_t)n, 0);
    memcpy(out, fallback, n);
    return out;
  }
  char *buf = (char *)malloc((size_t)msg_len + 1);
  if (!buf) {
    free(utf8_path);
    const char *fallback = "failed to remove host symlink probe";
    size_t n = strlen(fallback);
    moonbit_bytes_t out = moonbit_make_bytes((int32_t)n, 0);
    memcpy(out, fallback, n);
    return out;
  }
  snprintf(buf, (size_t)msg_len + 1, fmt, display_path, (unsigned long)error);
  free(utf8_path);
  moonbit_bytes_t out = moonbit_make_bytes(msg_len, 0);
  memcpy(out, buf, (size_t)msg_len);
  free(buf);
  return out;
}
#endif

// Empty bytes mean available (or a non-privilege creation failure so the
// calling test surfaces the underlying error); a single zero byte means
// unavailable due to ERROR_PRIVILEGE_NOT_HELD; any other non-empty byte buffer
// is a UTF-8 cleanup error message that must fail the probe immediately.
MOONBIT_FFI_EXPORT moonbit_bytes_t wasmoon_test_probe_host_symlink(void) {
#ifdef _WIN32
  DWORD capacity = GetTempPathW(0, NULL);
  if (!capacity) return moonbit_make_bytes(0, 0);
  size_t total = (size_t)capacity + 64;
  wchar_t *link = (wchar_t *)malloc(total * sizeof(*link));
  if (!link) return moonbit_make_bytes(0, 0);
  DWORD length = GetTempPathW(capacity + 1, link);
  if (!length || length > capacity) {
    free(link);
    return moonbit_make_bytes(0, 0);
  }
  int written = swprintf(link + length, total - length,
      L"wasmoon-symlink-probe-%lu-%ld", (unsigned long)GetCurrentProcessId(),
      (long)InterlockedIncrement(&wasmoon_test_symlink_probe_counter));
  if (written < 0) {
    free(link);
    return moonbit_make_bytes(0, 0);
  }
  // A dangling file link needs no target fixture and is removed immediately.
  if (CreateSymbolicLinkW(link, L"wasmoon-symlink-probe-target",
          SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE)) {
    if (!DeleteFileW(link)) {
      DWORD error = GetLastError();
      moonbit_bytes_t err = format_probe_cleanup_error(link, error);
      free(link);
      return err;
    }
    free(link);
    return moonbit_make_bytes(0, 0);
  }
  DWORD create_error = GetLastError();
  free(link);
  if (create_error == ERROR_PRIVILEGE_NOT_HELD) {
    return moonbit_make_bytes(1, 0);
  }
  return moonbit_make_bytes(0, 0);
#else
  return moonbit_make_bytes(0, 0);
#endif
}

MOONBIT_FFI_EXPORT int wasmoon_test_host_symlinks_required(void) {
  const char *value = getenv("WASMOON_TEST_REQUIRE_SYMLINKS");
  return value && *value && !(value[0] == '0' && value[1] == 0);
}
