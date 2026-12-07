///|
fn main {
  let dir_fd = @p1.scratch()
  let pre_fd = 3

  @p1.check(dir_fd > pre_fd)

  @p1.fd_close(pre_fd).unwrap()

  let dir_fdstat = @p1.fd_fdstat_get(dir_fd).unwrap()
  @p1.check(dir_fdstat.fs_filetype == @p1.FILETYPE_DIRECTORY)

  @p1.check(@p1.fd_fdstat_get(pre_fd).unwrap_err() == @p1.ERRNO_BADF)
}
