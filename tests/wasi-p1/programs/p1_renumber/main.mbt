///|
fn test_renumber(dir_fd : Int32) -> Unit {
  let pre_fd = 3

  @p1.check(dir_fd > pre_fd)

  let fd_from = @p1.path_open(
    dir_fd,
    0,
    "file1",
    @p1.OFLAGS_CREAT,
    @p1.RIGHTS_FD_READ | @p1.RIGHTS_FD_WRITE,
    0,
    0,
  ).unwrap()
  @p1.check(fd_from > 2)

  let fdstat_from = @p1.fd_fdstat_get(fd_from).unwrap()

  let fd_to = @p1.path_open(
    dir_fd,
    0,
    "file2",
    @p1.OFLAGS_CREAT,
    @p1.RIGHTS_FD_READ | @p1.RIGHTS_FD_WRITE,
    0,
    0,
  ).unwrap()
  @p1.check(fd_to > 2)

  @p1.fd_renumber(fd_from, fd_to).unwrap()

  @p1.check(@p1.fd_close(fd_from).unwrap_err() == @p1.ERRNO_BADF)

  let fdstat_to = @p1.fd_fdstat_get(fd_to).unwrap()
  @p1.check(fdstat_from.fs_filetype == fdstat_to.fs_filetype)
  @p1.check(fdstat_from.fs_flags == fdstat_to.fs_flags)
  @p1.check(fdstat_from.fs_rights_base == fdstat_to.fs_rights_base)
  @p1.check(fdstat_from.fs_rights_inheriting == fdstat_to.fs_rights_inheriting)

  @p1.fd_close(fd_to).unwrap()

  @p1.fd_renumber(0, 0).unwrap()
  let fd_file3 = @p1.path_open(
    dir_fd,
    0,
    "file3",
    @p1.OFLAGS_CREAT,
    @p1.RIGHTS_FD_READ | @p1.RIGHTS_FD_WRITE,
    0,
    0,
  ).unwrap()
  @p1.check(fd_file3 > 2)

  @p1.check(@p1.fd_renumber(fd_file3, 127) == Err(@p1.ERRNO_BADF))
  @p1.check(@p1.fd_renumber(fd_file3, -1) == Err(@p1.ERRNO_BADF))

  let fd_file4 = @p1.path_open(
    dir_fd,
    0,
    "file4",
    @p1.OFLAGS_CREAT,
    @p1.RIGHTS_FD_READ | @p1.RIGHTS_FD_WRITE,
    0,
    0,
  ).unwrap()
  @p1.check(fd_file4 > 2)
}

///|
fn test_renumber_loop(dir_fd : Int32) -> Unit {
  let mut cur = @p1.path_open(
    dir_fd,
    0,
    "file1",
    @p1.OFLAGS_CREAT,
    @p1.RIGHTS_FD_READ | @p1.RIGHTS_FD_WRITE,
    0,
    0,
  ).unwrap()

  for _ in 0..<2000 {
    let next = @p1.path_open(dir_fd, 0, "file1", 0, @p1.RIGHTS_FD_READ, 0, 0).unwrap()
    @p1.fd_renumber(cur, next).unwrap()
    cur = next
  }

  @p1.fd_close(cur).unwrap()
}

///|
fn main {
  let d = @p1.scratch()
  test_renumber(d)
  test_renumber_loop(d)
}
