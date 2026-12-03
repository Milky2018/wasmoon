#include "path_inline.h"
int main(int argc, char **argv) {
  if (argc != 2)
    return 1;
  if (wasmoon_wasi_symlinkat_portable("missing", AT_FDCWD, argv[1]) != 0)
    return 2;
  if (wasmoon_wasi_readlinkat_portable(AT_FDCWD, argv[1], NULL, 0) != 0)
    return 3;
  char data[16];
  if (wasmoon_wasi_readlinkat_portable(AT_FDCWD, argv[1], data, sizeof(data)) !=
      7)
    return 4;
  if (memcmp(data, "missing", 7) != 0)
    return 5;
  if (unlink(argv[1]) != 0)
    return 6;
  if (wasmoon_wasi_readlinkat_portable(AT_FDCWD, argv[1], NULL, 0) != -1)
    return 7;
  return errno == ENOENT ? 0 : 8;
}
