#include <assert.h>
#include <signal.h>
#include <stdlib.h>

int wasmoon_wasi_raise_signal(int);
static void handle(int sig) { _Exit(sig == SIGTERM ? 23 : 24); }

int main(void) {
  assert(wasmoon_wasi_raise_signal(0) == 0);
  assert(wasmoon_wasi_raise_signal(31) == -1);
  assert(wasmoon_wasi_raise_signal(-1) == -1);
  assert(signal(SIGTERM, handle) != SIG_ERR);
  wasmoon_wasi_raise_signal(15);
  return 24;
}
