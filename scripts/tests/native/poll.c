#include <assert.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>
#include <sys/resource.h>
#include <unistd.h>

int wasmoon_wasi_poll(const int *, const int *, int *, int, int);

int main(void) {
  int pipefd[2], ready[3];
  int null = open("/dev/null", O_RDONLY);
  assert(null >= 0 && pipe(pipefd) == 0);
  const int fds[] = {null, pipefd[0]}, read_events[] = {1, 1, 1};
  assert(wasmoon_wasi_poll(fds, read_events, ready, 2, 0) == 1);
  assert(ready[0] == 1 && ready[1] == 0);
  assert(wasmoon_wasi_poll(pipefd, read_events, ready, 1, 20) == 0 &&
         ready[0] == 0);
  assert(write(pipefd[1], "x", 1) == 1);
  assert(wasmoon_wasi_poll(fds, read_events, ready, 2, 0) == 2);
  assert(ready[0] == 1 && ready[1] == 1);
  char byte;
  assert(read(pipefd[0], &byte, 1) == 1);
  close(pipefd[1]);
  assert(wasmoon_wasi_poll(pipefd, read_events, ready, 1, 0) == 1 &&
         (ready[0] & 16));
  close(pipefd[0]);
  struct rlimit limit;
  assert(getrlimit(RLIMIT_NOFILE, &limit) == 0);
  if (limit.rlim_cur > 2048) {
    int high = fcntl(null, F_DUPFD, 2048);
    int repeated[] = {high, high, INT_MAX};
    assert(high >= 2048);
    assert(wasmoon_wasi_poll(repeated, read_events, ready, 3, 0) == 3);
    assert(ready[0] == 1 && ready[1] == 1 && ready[2] == 32);
    close(high);
  }
  FILE *file = tmpfile();
  assert(file);
  int mixed[] = {fileno(file), null, -1}, events[] = {4, 1, 1};
  assert(wasmoon_wasi_poll(mixed, events, ready, 3, 0) == 2);
  assert(ready[0] == 4 && ready[1] == 1 && ready[2] == 0);
  fclose(file);
  close(null);
  return 0;
}
