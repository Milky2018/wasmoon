///|
fn main {
  let dir_fd = @p1.scratch()

  @p1.path_create_directory(dir_fd, "subdir").unwrap()

  let file_stat = @p1.path_filestat_get(dir_fd, 0, "subdir").unwrap()
  @p1.check(file_stat.filetype == @p1.FILETYPE_DIRECTORY)

  let file_stat = @p1.path_filestat_get(
    dir_fd,
    @p1.LOOKUPFLAGS_SYMLINK_FOLLOW,
    "subdir",
  ).unwrap()
  @p1.check(file_stat.filetype == @p1.FILETYPE_DIRECTORY)

  @p1.create_file(dir_fd, "subdir/file")

  let file_stat = @p1.path_filestat_get(dir_fd, 0, "subdir/file").unwrap()
  @p1.check(file_stat.filetype == @p1.FILETYPE_REGULAR_FILE)

  let file_stat = @p1.path_filestat_get(
    dir_fd,
    @p1.LOOKUPFLAGS_SYMLINK_FOLLOW,
    "subdir/file",
  ).unwrap()
  @p1.check(file_stat.filetype == @p1.FILETYPE_REGULAR_FILE)

  @p1.path_symlink("subdir/file", dir_fd, "link1").unwrap()

  let file_stat = @p1.path_filestat_get(dir_fd, 0, "link1").unwrap()
  @p1.check(file_stat.filetype == @p1.FILETYPE_SYMBOLIC_LINK)

  let file_stat = @p1.path_filestat_get(
    dir_fd,
    @p1.LOOKUPFLAGS_SYMLINK_FOLLOW,
    "link1",
  ).unwrap()
  @p1.check(file_stat.filetype == @p1.FILETYPE_REGULAR_FILE)

  @p1.path_symlink("subdir", dir_fd, "link2").unwrap()

  let file_stat = @p1.path_filestat_get(dir_fd, 0, "link2").unwrap()
  @p1.check(file_stat.filetype == @p1.FILETYPE_SYMBOLIC_LINK)

  let file_stat = @p1.path_filestat_get(
    dir_fd,
    @p1.LOOKUPFLAGS_SYMLINK_FOLLOW,
    "link2",
  ).unwrap()
  @p1.check(file_stat.filetype == @p1.FILETYPE_DIRECTORY)

  @p1.path_unlink_file(dir_fd, "link1").unwrap()
  @p1.path_unlink_file(dir_fd, "link2").unwrap()
  @p1.path_unlink_file(dir_fd, "subdir/file").unwrap()
  @p1.path_remove_directory(dir_fd, "subdir").unwrap()
}
