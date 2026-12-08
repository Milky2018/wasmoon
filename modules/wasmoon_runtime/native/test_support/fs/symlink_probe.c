#include "moonbit.h"
#include <stdlib.h>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>

static volatile LONG wasmoon_test_symlink_probe_counter;
#endif

// Only a missing privilege means "unavailable". Other failures report success
// so the calling test still runs and reports the underlying error.
MOONBIT_FFI_EXPORT int wasmoon_test_probe_host_symlink(void) {
#ifdef _WIN32
  wchar_t link[MAX_PATH + 64];
  DWORD length = GetTempPathW(MAX_PATH + 1, link);
  if (!length || length > MAX_PATH) return 1;
  int written = swprintf(link + length, sizeof(link) / sizeof(*link) - length,
      L"wasmoon-symlink-probe-%lu-%ld", (unsigned long)GetCurrentProcessId(),
      (long)InterlockedIncrement(&wasmoon_test_symlink_probe_counter));
  if (written < 0) return 1;
  // A dangling file link needs no target fixture and is removed immediately.
  if (CreateSymbolicLinkW(link, L"wasmoon-symlink-probe-target",
          SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE)) {
    DeleteFileW(link);
    return 1;
  }
  return GetLastError() != ERROR_PRIVILEGE_NOT_HELD;
#else
  return 1;
#endif
}

MOONBIT_FFI_EXPORT int wasmoon_test_host_symlinks_required(void) {
  const char *value = getenv("WASMOON_TEST_REQUIRE_SYMLINKS");
  return value && *value && !(value[0] == '0' && value[1] == 0);
}
