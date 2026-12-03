#include "windows_fs.h"
#include <assert.h>
#include <direct.h>
#include <errno.h>
#include <io.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void put(const char *path, const char *bytes) {
  FILE *f = fopen(path, "wb");
  assert(f && fwrite(bytes, 1, strlen(bytes), f) == strlen(bytes));
  assert(fclose(f) == 0);
}

static void expect(const char *path, const char *bytes) {
  char buf[128];
  FILE *f = fopen(path, "rb");
  assert(f);
  size_t length = fread(buf, 1, sizeof(buf), f);
  assert(length == strlen(bytes) && !memcmp(buf, bytes, length));
  fclose(f);
}

static void absolute(const wchar_t *name, char *out, int size) {
  wchar_t wide[4096];
  DWORD n = GetFullPathNameW(name, 4096, wide, NULL);
  assert(n > 0 && n < 4096);
  assert(WideCharToMultiByte(CP_UTF8, 0, wide, -1, out, size, NULL, NULL));
}

static void file_semantics(int root) {
  const char unicode[] = "\xe4\xb8\xad\xe6\x96\x87\xf0\x9f\x98\x80.txt";
  int file = wasmoon_windows_openat(
      root, unicode, _O_RDWR | _O_CREAT | WASMOON_O_NOFOLLOW, 0600);
  assert(file >= 0 && _write(file,
                             "a\r\nb\x1a"
                             "c",
                             6) == 6);
  char bytes[16];
  assert(_lseek(file, 0, SEEK_SET) == 0 && _read(file, bytes, 16) == 6 &&
         !memcmp(bytes,
                 "a\r\nb\x1a"
                 "c",
                 6));
  assert(wasmoon_windows_close(file) == 0);
  put("data", "0123456789");
  file = wasmoon_windows_openat(root, "data", _O_RDWR, 0);
  assert(file >= 0 && _lseek(file, 5, SEEK_SET) == 5);
  assert(MoveFileW(L"data", L"moved-data"));
  put("data", "replacement");
  assert(wasmoon_windows_pread(file, bytes, 3, 1) == 3 &&
         !memcmp(bytes, "123", 3));
  assert(wasmoon_windows_pwrite(file, "\r\n\x1a", 3, 2) == 3);
  assert(_lseek(file, 0, SEEK_CUR) == 5 &&
         wasmoon_windows_pread(file, bytes, 4, 100) == 0);
  expect("moved-data", "01\r\n\x1a"
                       "56789");
  expect("data", "replacement");
  assert(wasmoon_windows_ftruncate(file, -1) == -1);
  assert(wasmoon_windows_ftruncate(file, 3) == 0 &&
         _lseek(file, 0, SEEK_CUR) == 5);
  expect("moved-data", "01\r");
  assert(wasmoon_windows_close(file) == 0);
  file = wasmoon_windows_openat(root, "data", _O_RDONLY, 0);
  assert(file >= 0 && wasmoon_windows_pwrite(file, "bad", 3, 0) == -1);
  assert(wasmoon_windows_close(file) == 0);
  expect("data", "replacement");
  assert(wasmoon_windows_ftruncate(1234567, 0) == -1 &&
         wasmoon_windows_close(1234567) == -1);
  int a = wasmoon_windows_openat(root, "first", _O_RDWR | _O_CREAT | _O_APPEND,
                                 0600);
  int b = wasmoon_windows_openat(root, "second", _O_RDWR | _O_CREAT, 0600);
  assert(a >= 0 && b >= 0 && wasmoon_windows_dup2(a, b) == b);
  assert(wasmoon_windows_getfl(b) & _O_APPEND);
  assert(wasmoon_windows_setfl(b, _O_RDWR) == 0 &&
         !(wasmoon_windows_getfl(a) & _O_APPEND));
  assert(wasmoon_windows_write(b, "same", 4) == 4);
  expect("first", "same");
  expect("second", "");
  wasmoon_windows_close(a);
  assert((wasmoon_windows_getfl(b) & _O_RDWR) != 0);
  wasmoon_windows_close(b);
}

static void directories(int root) {
  int parent = wasmoon_windows_openat(root, ".", WASMOON_O_DIRECTORY, 0);
  int file =
      wasmoon_windows_openat(parent, "writeonly", _O_WRONLY | _O_CREAT, 0600);
  assert(parent >= 0 && file >= 0 && wasmoon_windows_close(file) == 0);
  assert(wasmoon_windows_symlinkat("writeonly", parent, "wlink") == 0);
  assert(wasmoon_windows_is_symlink_at(parent, "wlink") == 1);
  wasmoon_windows_close(parent);
  assert(_mkdir("held") == 0);
  put("held/file", "target");
  int held = wasmoon_windows_openat(root, "held", WASMOON_O_DIRECTORY, 0);
  assert(held >= 0 && MoveFileW(L"held", L"relocated") && _mkdir("held") == 0);
  assert(wasmoon_windows_linkat(held, "file", held, "hard", 0) == 0);
  assert(wasmoon_windows_linkat(held, "file", held, "hard", 0) == -1);
  assert(wasmoon_windows_renameat(held, "file", held, "target") == 0);
  assert(wasmoon_windows_symlinkat("target", held, "link") == 0);
  expect("relocated/hard", "target");
  expect("relocated/link", "target");
  assert(_access("held/link", 0) == -1);
  char buf[512];
  assert(wasmoon_windows_readlinkat(held, "link", buf, sizeof(buf)) == 6 &&
         !memcmp(buf, "target", 6));
  assert(wasmoon_windows_close(held) == 0);
  assert(_mkdir("from") == 0 && _mkdir("to") == 0);
  assert(wasmoon_windows_renameat(root, "from", root, "to") == 0 &&
         _access("from", 0) == -1);
  assert(_mkdir("from") == 0);
  put("to/keep", "retained");
  assert(wasmoon_windows_renameat(root, "from", root, "to") == -1);
  expect("to/keep", "retained");
  put("replace", "replace");
  assert(wasmoon_windows_renameat(root, "from", root, "replace") == 0);
  put("from", "retain");
  assert(wasmoon_windows_renameat(root, "from", root, "replace") == -1);
  expect("from", "retain");
  assert(wasmoon_windows_renameat(root, "absent", root, "dest") == -1);
  put("now-exists", "yes");
  assert(wasmoon_windows_renameat(root, "now-exists", root, "dest") == 0);
  expect("dest", "yes");
}

static void permissions(int root) {
  const char *invalid[] = {"..", "../outside", "sub/file", "sub\\file",
                           "file:stream"};
  for (unsigned i = 0; i < sizeof(invalid) / sizeof(*invalid); ++i)
    assert(wasmoon_windows_openat(root, invalid[i], _O_CREAT | _O_WRONLY,
                                  0600) == -1);
  assert(wasmoon_windows_open(".", WASMOON_O_DIRECTORY | _O_RDWR, 0) == -1);
  assert(wasmoon_windows_openat(root, "data",
                                WASMOON_O_DIRECTORY | _O_WRONLY | _O_TRUNC,
                                0) == -1);
  expect("data", "replacement");
  char base[8192], outside[8192], link[8192], target[8192];
  absolute(L".", base, sizeof(base));
  absolute(L"../outside", outside, sizeof(outside));
  absolute(L"outside-link", link, sizeof(link));
  put("../outside", "keep");
  assert(wasmoon_windows_symlinkat("../outside", root, "outside-link") == 0);
  assert(wasmoon_windows_is_symlink_at(root, "outside-link") == 1);
  assert(wasmoon_windows_openat(root, "outside-link",
                                WASMOON_O_NOFOLLOW | _O_WRONLY | _O_TRUNC,
                                0) == -1);
  expect("../outside", "keep");
  assert(wasmoon_windows_path_within_base(base, link) == 0);
  assert(wasmoon_windows_path_within_base(base, outside) == 0);
  absolute(L"new", target, sizeof(target));
  assert(wasmoon_windows_path_within_base(base, target) == 1);
  assert(wasmoon_windows_symlinkat(outside, root, "absolute-link") == 0);
  int64_t n =
      wasmoon_windows_readlinkat(root, "absolute-link", link, sizeof(link));
  assert(n > 0 && n < sizeof(link));
  link[n] = 0;
  for (char *p = outside; *p; ++p)
    if (*p == '\\')
      *p = '/';
  assert(!strcmp(link, outside));
  absolute(L"hard-absolute", link, sizeof(link));
  absolute(L"data", target, sizeof(target));
  assert(wasmoon_windows_linkat(0, target, 0, link, 0) == 0);
  expect("hard-absolute", "replacement");
  strcat(link, "/");
  assert(wasmoon_windows_linkat(0, target, 0, link, 0) == -1);
  absolute(L"symlink-absolute", link, sizeof(link));
  assert(wasmoon_windows_symlinkat("data", 0, link) == 0);
  expect("symlink-absolute", "replacement");
  assert(wasmoon_windows_symlinkat("missing", root, "data") == -1 &&
         errno == ENOENT);
  assert(wasmoon_windows_symlinkat("missing", root, "to") == -1 &&
         errno == ENOENT);
}

int main(void) {
  int root = wasmoon_windows_open(".", WASMOON_O_DIRECTORY, 0);
  assert(root >= 0);
  file_semantics(root);
  directories(root);
  permissions(root);
  assert(_mkdir("sensitive/base") == 0 && _mkdir("sensitive/BASE") == 0);
  char base[8192], candidate[8192];
  absolute(L"sensitive/base", base, sizeof(base));
  absolute(L"sensitive/BASE/new", candidate, sizeof(candidate));
  assert(!wasmoon_windows_path_within_base(base, candidate));
  absolute(L"sensitive/base/new", candidate, sizeof(candidate));
  assert(wasmoon_windows_path_within_base(base, candidate));
  absolute(L".", base, sizeof(base));
  absolute(L"../ROOT/new", candidate, sizeof(candidate));
  assert(wasmoon_windows_path_within_base(base, candidate));
  assert(wasmoon_windows_close(root) == 0);
  return 0;
}
