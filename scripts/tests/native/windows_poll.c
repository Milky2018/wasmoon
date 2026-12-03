#include "windows_io.h"
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <io.h>
#include <stdio.h>
#include <string.h>

int wasmoon_windows_poll_scan_count(void);

static int ready(int fd, int event, int timeout) {
  int out;
  int n = wasmoon_windows_poll(&fd, &event, &out, 1, timeout);
  assert(n == (out != 0));
  return out;
}

static volatile ULONG_PTR delivered;
static void CALLBACK apc(ULONG_PTR value) { delivered = value; }

static DWORD WINAPI delayed_write(void *writer) {
  Sleep(80);
  assert(_write(*(int *)writer, "abc", 3) == 3);
  return 0;
}

static void pipes_and_sockets(void) {
  int p[2], sockets[2], out[4], reads[] = {1, 1};
  assert(_pipe(p, 4096, _O_BINARY | _O_NOINHERIT) == 0);
  int null = _open("NUL", _O_RDONLY);
  int mixed[] = {null, p[0]};
  assert(null >= 0 && wasmoon_windows_poll(mixed, reads, out, 2, 0) == 1);
  assert(out[0] == 1 && out[1] == 0);
  _close(null);
  assert(QueueUserAPC(apc, GetCurrentThread(), 7));
  assert(wasmoon_windows_poll(p, reads, out, 1, 1000) == -1 && errno == EINTR &&
         delivered == 7);
  assert(ready(p[1], 4, 0) == 4);
  int n = 0;
  while (ready(p[1], 4, 0)) {
    assert(++n <= 1048576 && _write(p[1], "x", 1) == 1);
  }
  char bytes[8];
  assert(_read(p[0], bytes, 1) == 1 && ready(p[1], 4, 0) == 4);
  while (--n)
    assert(_read(p[0], bytes, 1) == 1);
  assert(wasmoon_windows_notification_pipe(sockets) == 0);
  for (int i = 0; i < 2; i++) {
    DWORD flags;
    assert(GetHandleInformation((HANDLE)wasmoon_windows_socket_get(sockets[i]),
                                &flags));
    assert(!(flags & HANDLE_FLAG_INHERIT));
  }
  mixed[0] = p[0];
  mixed[1] = sockets[0];
  assert(wasmoon_windows_setfl(sockets[0], WASMOON_O_NONBLOCK) == 0);
  assert(wasmoon_windows_getfl(sockets[0]) & WASMOON_O_NONBLOCK);
  assert(wasmoon_windows_read(sockets[0], bytes, 1) == -1 && errno == EAGAIN);
  assert(wasmoon_windows_write(sockets[1], "abc", 3) == 3);
  assert(wasmoon_windows_poll(mixed, reads, out, 2, 1000) == 1 && out[0] == 0 &&
         out[1] == 1);
  int repeated[] = {sockets[0], sockets[0]};
  assert(wasmoon_windows_poll(repeated, reads, out, 2, 1000) == 2 &&
         out[0] == 1 && out[1] == 1);
  assert(wasmoon_windows_bytes_available(sockets[0]) == 3);
  assert(wasmoon_windows_read(sockets[0], bytes, 3) == 3 &&
         !memcmp(bytes, "abc", 3));
  assert(wasmoon_windows_setfl(sockets[0], 0) == 0);
  assert(wasmoon_host_claim_input(p[0]) == 0);
  int scans = wasmoon_windows_poll_scan_count();
  assert(ready(p[0], 1, 120) == 0 &&
         wasmoon_windows_poll_scan_count() - scans <= 3);
  scans = wasmoon_windows_poll_scan_count();
  HANDLE worker = CreateThread(NULL, 0, delayed_write, &p[1], 0, NULL);
  assert(worker && wasmoon_windows_poll(mixed, reads, out, 2, 1000) == 1);
  assert(out[0] == 1 && out[1] == 0 &&
         wasmoon_windows_poll_scan_count() - scans <= 3);
  assert(WaitForSingleObject(worker, 1000) == WAIT_OBJECT_0);
  CloseHandle(worker);
  assert(wasmoon_windows_read(p[0], bytes, 3) == 3 && !memcmp(bytes, "abc", 3));
  assert(wasmoon_windows_setfl(p[0], WASMOON_O_NONBLOCK) == 0);
  assert(wasmoon_windows_read(p[0], bytes, 0) == 0);
  assert(wasmoon_windows_read(p[0], bytes, 1) < 0 && errno == EAGAIN);
  for (int i = 0; i < 20; i++) {
    assert(ready(p[0], 1, 0) == 0);
    wasmoon_host_release_input(p[0]);
    assert(_write(p[1], "x", 1) == 1 && _read(p[0], bytes, 1) == 1);
    assert(wasmoon_host_claim_input(p[0]) == 0);
  }
  wasmoon_host_release_input(p[0]);
  assert(_write(p[1], "x", 1) == 1 && _close(p[1]) == 0);
  assert((ready(p[0], 1, 1000) & 17) == 17);
  assert(_read(p[0], bytes, 1) == 1 && ready(p[0], 1, 0) & 16);
  wasmoon_windows_close(p[0]);
  assert(shutdown(wasmoon_windows_socket_get(sockets[1]), SD_SEND) == 0);
  assert(ready(sockets[0], 1, 1000));
  wasmoon_windows_close(sockets[0]);
  assert(ready(sockets[0], 1, 0) == 32);
  wasmoon_windows_close(sockets[1]);
  FILE *f = fopen("ordinary", "w+b");
  assert(f);
  int fds[] = {_fileno(f), _fileno(f), -1, 1234567}, events[] = {1, 4, 1, 1};
  assert(wasmoon_windows_poll(fds, events, out, 4, 0) == 3);
  assert(out[0] == 1 && out[1] == 4 && !out[2] && out[3] == 32);
  fclose(f);
}

static void enqueue(HANDLE h, WCHAR ch, BOOL down) {
  INPUT_RECORD r = {0};
  r.EventType = KEY_EVENT;
  r.Event.KeyEvent.bKeyDown = down;
  r.Event.KeyEvent.wRepeatCount = 1;
  r.Event.KeyEvent.uChar.UnicodeChar = ch;
  DWORD written;
  assert(WriteConsoleInputW(h, &r, 1, &written) && written == 1);
}

static void console(int exclusive) {
  FreeConsole();
  assert(AllocConsole());
  HANDLE h = CreateFileW(L"CONIN$", GENERIC_READ | GENERIC_WRITE,
                         FILE_SHARE_READ | FILE_SHARE_WRITE, NULL,
                         OPEN_EXISTING, 0, NULL);
  assert(h != INVALID_HANDLE_VALUE && SetConsoleMode(h, ENABLE_LINE_INPUT));
  int fd = _open_osfhandle((intptr_t)h, _O_BINARY);
  assert(fd >= 0);
  if (exclusive)
    assert(wasmoon_host_claim_input(fd) == 0);
  enqueue(h, L'\r', FALSE);
  enqueue(h, L'x', TRUE);
  int scans = wasmoon_windows_poll_scan_count();
  assert(ready(fd, 1, exclusive ? 80 : 0) == 0);
  assert(!exclusive || wasmoon_windows_poll_scan_count() - scans <= 3);
  enqueue(h, L'\r', TRUE);
  if (exclusive) {
    char actual[32], expected[32];
    DWORD n;
    assert(ready(fd, 1, 1000) == 1);
    int len = wasmoon_windows_read(fd, actual, sizeof(actual));
    wasmoon_host_release_input(fd);
    enqueue(h, L'x', TRUE);
    enqueue(h, L'\r', TRUE);
    assert(ReadFile(h, expected, sizeof(expected), &n, NULL));
    assert(len > 0 && len == (int)n && actual[0] == 'x' &&
           !memcmp(actual, expected, n));
  } else {
    for (int i = 0; i < 3; i++) {
      assert(ready(fd, 1, 0) == 1);
      INPUT_RECORD records[64];
      DWORD count;
      assert(PeekConsoleInputW(h, records, 64, &count));
      int keys = 0;
      for (DWORD j = 0; j < count; j++)
        if (records[j].EventType == KEY_EVENT) {
          KEY_EVENT_RECORD key = records[j].Event.KeyEvent;
          assert(key.bKeyDown == (keys != 0) &&
                 key.uChar.UnicodeChar == (keys == 1 ? L'x' : L'\r'));
          keys++;
        }
      assert(keys == 3);
    }
  }
  wasmoon_windows_close(fd);
  FreeConsole();
}

int main(void) {
  pipes_and_sockets();
  console(0);
  console(1);
  return 0;
}
