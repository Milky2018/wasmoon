///|
fn main {
  let dir_fd = @p1.scratch()
  let pre_fd = 3

  @p1.check(dir_fd > pre_fd)

  let old_dir_filestat = @p1.fd_filestat_get(dir_fd).unwrap()

  @p1.fd_renumber(dir_fd, pre_fd).unwrap()

  let new_dir_filestat = @p1.fd_filestat_get(pre_fd).unwrap()

  @p1.check(old_dir_filestat.dev == new_dir_filestat.dev)
  @p1.check(old_dir_filestat.ino == new_dir_filestat.ino)

  @p1.check(@p1.fd_fdstat_get(dir_fd).unwrap_err() == @p1.ERRNO_BADF)
}
