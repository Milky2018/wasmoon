///|
struct Entry {
  next : Int64
  ino : Int64
  kind : Int32
  name : String
}

///|
fn entries(
  fd : Int32,
  cookie : Int64,
  size~ : Int32 = 256,
) -> (Array[Entry], Bool) {
  let b = @p1.buffer(size)
  let n = @p1.fd_readdir(fd, b, size, cookie).unwrap()
  @p1.check(n <= size)
  let rows = []
  for pos = 0; pos + 24 <= n; {
    let len = @p1.i32(b, pos + 16)
    if pos + 24 + len > n {
      break
    }
    rows.push({
      next: @p1.i64(b, pos),
      ino: @p1.i64(b, pos + 8),
      kind: b[pos + 20].to_int(),
      name: @utf8.decode(Bytes::from_array(b[pos + 24:pos + 24 + len])) catch {
        _ => abort("invalid directory entry")
      },
    })
    continue pos + 24 + len
  }
  (rows, n < size)
}

///|
fn check_empty(fd : Int32) -> Unit {
  let stat = @p1.fd_filestat_get(fd).unwrap()
  let (rows, eof) = entries(fd, 0)
  rows.sort_by_key(e => e.name)
  @p1.check(eof && rows.length() == 2)
  @p1.check(
    rows[0].name == "." &&
    rows[0].kind == @p1.FILETYPE_DIRECTORY &&
    rows[0].ino == stat.ino,
  )
  @p1.check(rows[1].name == ".." && rows[1].kind == @p1.FILETYPE_DIRECTORY)
}

///|
fn main {
  let d = @p1.scratch()
  let rights = @p1.RIGHTS_FD_READ |
    @p1.RIGHTS_FD_WRITE |
    @p1.additional_rights(@p1.RIGHTS_FD_FILESTAT_GET)
  check_empty(d)
  let fd = @p1.open_file(d, "file", rights, create=true)
  let st = @p1.fd_filestat_get(fd).unwrap()
  @p1.fd_close(fd).unwrap()
  @p1.path_create_directory(d, "nested").unwrap()
  let sub = @p1.path_open(
    d,
    0,
    "nested",
    0,
    @p1.additional_rights(@p1.RIGHTS_FD_READDIR | @p1.RIGHTS_FD_FILESTAT_GET),
    0,
    0,
  ).unwrap()
  let (rows, eof) = entries(d, 0)
  @p1.check(eof && rows.length() == 4)
  let (last, eof) = entries(d, rows[2].next)
  @p1.check(eof && last.length() == 1 && last[0].name == rows[3].name)
  let names = rows.map(e => e.name)
  names.sort()
  @p1.check(names == [".", "..", "file", "nested"])
  @p1.check(
    rows.any(e => {
      e.name == "file" && e.kind == @p1.FILETYPE_REGULAR_FILE && e.ino == st.ino
    }),
  )
  @p1.check(
    rows.any(e => {
      e.name == "nested" &&
      e.kind == @p1.FILETYPE_DIRECTORY &&
      e.ino == @p1.fd_filestat_get(sub).unwrap().ino
    }),
  )
  check_empty(sub)
  @p1.fd_close(sub).unwrap()
  @p1.path_unlink_file(d, "file").unwrap()
  @p1.path_remove_directory(d, "nested").unwrap()
  for i in 0..<1000 {
    @p1.fd_close(@p1.open_file(d, "file.\{i}", rights, create=true)).unwrap()
  }
  let mut total = 0
  for cookie = 0L {
    let (page, eof) = entries(d, cookie)
    total += page.length()
    if eof {
      break
    }
    continue page[page.length() - 1].next
  }
  @p1.check(total == 1002)
  for i in 0..<1000 {
    @p1.path_unlink_file(d, "file.\{i}").unwrap()
  }
  let name = "Действие"
  @p1.fd_close(@p1.open_file(d, name, rights, create=true)).unwrap()
  for size = 0; ; size = size + 1 {
    let (page, eof) = entries(d, 0, size~)
    if page.any(e => e.name == name) {
      break
    }
    @p1.check(!eof)
  }
  @p1.path_unlink_file(d, name).unwrap()
  @p1.fd_close(@p1.open_file(d, "a", rights, create=true)).unwrap()
  let (page, _) = entries(d, 0, size=128)
  let past = @p1.fd_readdir(
    d,
    @p1.buffer(128),
    128,
    page[page.length() - 1].next + 1,
  ).unwrap()
  @p1.check(past == 0)
  @p1.path_unlink_file(d, "a").unwrap()
}
