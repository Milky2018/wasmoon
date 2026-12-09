#include "windows_fs.h"
#include <assert.h>
#include <errno.h>
#include <io.h>
#include <process.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>

int wasmoon_test_disable_symlink_privilege(void);
int wasmoon_test_remove_symlink_privilege(void);
int wasmoon_test_restore_token(void);
int wasmoon_test_has_symlink_privilege(void);
DWORD wasmoon_test_raw_symlink(const wchar_t *path);

// Change only this disposable process token before launching its guest.
static void remove_process_privilege(void) {
  HANDLE token;
  TOKEN_PRIVILEGES privileges = {0};
  assert(OpenProcessToken(GetCurrentProcess(),
                          TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, &token));
  privileges.PrivilegeCount = 1;
  privileges.Privileges[0].Attributes = SE_PRIVILEGE_REMOVED;
  assert(LookupPrivilegeValueW(NULL, L"SeCreateSymbolicLinkPrivilege",
                               &privileges.Privileges[0].Luid));
  SetLastError(ERROR_SUCCESS);
  assert(AdjustTokenPrivileges(token, FALSE, &privileges, 0, NULL, NULL));
  DWORD error = GetLastError();
  assert(error == ERROR_SUCCESS || error == ERROR_NOT_ALL_ASSIGNED);
  CloseHandle(token);
}

int wmain(int argc, wchar_t **argv) {
  assert(argc >= 2);
  if (!wcscmp(argv[1], L"guest")) {
    assert(argc == 4);
    remove_process_privilege();
    const wchar_t *args[] = {
        L"wasmoon", L"run",  L"../symlink.wasm",
        L"--dir",   L".::.", !wcscmp(argv[3], L"interp") ? L"--no-jit" : NULL,
        NULL};
    return (int)_wspawnv(_P_WAIT, argv[2], args);
  }
  if (!wcscmp(argv[1], L"probe")) {
    assert(argc == 3);
    remove_process_privilege();
    const wchar_t *args[] = {
        L"moon",
        L"test",
        L"--target",
        L"native",
        L"--no-parallelize",
        L"-p",
        L"Milky2018/wasmoon_runtime/native/test_support/fs",
        NULL};
    return (int)_wspawnv(_P_WAIT, argv[2], args);
  }
  assert(argc == 2);
  int enabled = !wcscmp(argv[1], L"1");
  int root = wasmoon_windows_open(".", WASMOON_O_DIRECTORY, 0);
  assert(root >= 0);
  FILE *file = fopen("target", "wb");
  assert(file && fputs("target", file) >= 0 && fclose(file) == 0);
  assert(wasmoon_test_disable_symlink_privilege());
  assert(wasmoon_test_has_symlink_privilege() == 1);
  assert(wasmoon_windows_symlinkat("target", root, "disabled-link") == 0);
  assert(wasmoon_windows_is_symlink_at(root, "disabled-link") == 1);
  assert(wasmoon_test_restore_token());
  assert(wasmoon_test_remove_symlink_privilege());
  assert(wasmoon_test_has_symlink_privilege() == 0);
  assert(wasmoon_test_raw_symlink(L"raw-control") ==
         (enabled ? ERROR_SUCCESS : ERROR_PRIVILEGE_NOT_HELD));
  wchar_t wide[MAX_PATH];
  char absolute[MAX_PATH * 4];
  assert(GetFullPathNameW(L"absolute-dangling", MAX_PATH, wide, NULL) <
         MAX_PATH);
  assert(WideCharToMultiByte(CP_UTF8, 0, wide, -1, absolute, sizeof(absolute),
                             NULL, NULL));
  for (int i = 0; i < 3; ++i) {
    int rc = i == 0   ? wasmoon_windows_symlinkat("missing", 0, absolute)
             : i == 1 ? wasmoon_windows_symlinkat("target", root, "link")
                      : wasmoon_windows_symlinkat("missing", root, "dangling");
    if (enabled)
      assert(rc == 0);
    else
      assert(rc == -1 && errno == EPERM);
  }
  if (enabled) {
    assert(wasmoon_windows_symlinkat("target", root, "link") == -1);
    char bytes[6];
    file = fopen("link", "rb");
    assert(file && fread(bytes, 1, 6, file) == 6 &&
           !memcmp(bytes, "target", 6));
    fclose(file);
  }
  assert(wasmoon_test_has_symlink_privilege() == 0);
  BOOL created = CreateSymbolicLinkW(
      L"control", L"target", SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE);
  if (enabled)
    assert(created);
  else
    assert(!created && GetLastError() == ERROR_PRIVILEGE_NOT_HELD);
  assert(wasmoon_test_restore_token());
  assert(wasmoon_windows_close(root) == 0);
  return 0;
}
