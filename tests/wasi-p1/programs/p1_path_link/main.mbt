///|
fn main {
  let dir_fd = @p1.scratch()

  let create_fd = @p1.path_open(
    dir_fd,
    0,
    "file",
    @p1.OFLAGS_CREAT,
    @p1.additional_rights(@p1.RIGHTS_FD_FILESTAT_GET),
    0,
    0,
  ).unwrap()
  @p1.fd_close(create_fd).unwrap()

  let file_fd = @p1.path_open(
    dir_fd,
    0,
    "file",
    0,
    @p1.additional_rights(@p1.RIGHTS_FD_FILESTAT_GET),
    0,
    0,
  ).unwrap()

  @p1.path_link(dir_fd, 0, "file", dir_fd, "link").unwrap()

  let link_fd = @p1.path_open(
    dir_fd,
    0,
    "link",
    0,
    @p1.additional_rights(@p1.RIGHTS_FD_FILESTAT_GET),
    0,
    0,
  ).unwrap()

  @p1.check(
    @p1.fd_fdstat_get(file_fd).unwrap() == @p1.fd_fdstat_get(link_fd).unwrap(),
  )
  @p1.check(
    @p1.fd_filestat_get(file_fd).unwrap() ==
    @p1.fd_filestat_get(link_fd).unwrap(),
  )
  @p1.fd_close(link_fd).unwrap() // needed for Windows
  @p1.path_unlink_file(dir_fd, "link").unwrap()

  @p1.path_create_directory(dir_fd, "subdir").unwrap()
  let subdir_fd = @p1.path_open(
    dir_fd,
    0,
    "subdir",
    @p1.OFLAGS_DIRECTORY,
    @p1.additional_rights(
      @p1.RIGHTS_PATH_OPEN |
      @p1.RIGHTS_PATH_LINK_TARGET |
      @p1.RIGHTS_PATH_UNLINK_FILE,
    ),
    @p1.additional_rights(@p1.RIGHTS_FD_FILESTAT_GET),
    0,
  ).unwrap()
  @p1.path_link(dir_fd, 0, "file", subdir_fd, "link").unwrap()
  let link_fd = @p1.path_open(
    subdir_fd,
    0,
    "link",
    0,
    @p1.additional_rights(@p1.RIGHTS_FD_FILESTAT_GET),
    0,
    0,
  ).unwrap()
  @p1.check(
    @p1.fd_fdstat_get(file_fd).unwrap() == @p1.fd_fdstat_get(link_fd).unwrap(),
  )
  @p1.check(
    @p1.fd_filestat_get(file_fd).unwrap() ==
    @p1.fd_filestat_get(link_fd).unwrap(),
  )
  @p1.fd_close(link_fd).unwrap() // needed for Windows
  @p1.path_unlink_file(subdir_fd, "link").unwrap()
  @p1.fd_close(subdir_fd).unwrap() // needed for Windows
  @p1.path_remove_directory(dir_fd, "subdir").unwrap()

  @p1.create_file(dir_fd, "link")

  @p1.check(
    @p1.path_link(dir_fd, 0, "file", dir_fd, "link").unwrap_err() ==
    @p1.ERRNO_EXIST,
  )
  @p1.path_unlink_file(dir_fd, "link").unwrap()

  @p1.check(
    @p1.path_link(dir_fd, 0, "file", dir_fd, "file").unwrap_err() ==
    @p1.ERRNO_EXIST,
  )

  @p1.path_create_directory(dir_fd, "link").unwrap()

  @p1.check(
    @p1.path_link(dir_fd, 0, "file", dir_fd, "link").unwrap_err() ==
    @p1.ERRNO_EXIST,
  )
  @p1.path_remove_directory(dir_fd, "link").unwrap()

  @p1.path_create_directory(dir_fd, "subdir").unwrap()
  let subdir_fd = @p1.path_open(
    dir_fd,
    0,
    "subdir",
    @p1.OFLAGS_DIRECTORY,
    @p1.additional_rights(
      @p1.RIGHTS_PATH_OPEN |
      @p1.RIGHTS_PATH_LINK_TARGET |
      @p1.RIGHTS_PATH_UNLINK_FILE,
    ),
    @p1.additional_rights(@p1.RIGHTS_FD_FILESTAT_GET),
    0,
  ).unwrap()

  @p1.check(
    [@p1.ERRNO_PERM, @p1.ERRNO_ACCES].contains(
      @p1.path_link(dir_fd, 0, "subdir", dir_fd, "link").unwrap_err(),
    ),
  )
  @p1.fd_close(subdir_fd).unwrap()
  @p1.path_remove_directory(dir_fd, "subdir").unwrap()

  @p1.check(
    @p1.path_link(dir_fd, 0, "file", dir_fd, "link/").unwrap_err() ==
    @p1.ERRNO_NOENT,
  )

  if !@p1.has_env("NO_DANGLING_FILESYSTEM=1") {
    @p1.path_symlink("target", dir_fd, "symlink").unwrap()

    @p1.path_link(dir_fd, 0, "symlink", dir_fd, "link").unwrap()
    @p1.path_unlink_file(dir_fd, "symlink").unwrap()
    @p1.path_unlink_file(dir_fd, "link").unwrap()

    @p1.path_symlink("symlink", dir_fd, "symlink").unwrap()

    @p1.path_link(dir_fd, 0, "symlink", dir_fd, "link").unwrap()
    @p1.path_unlink_file(dir_fd, "symlink").unwrap()
    @p1.path_unlink_file(dir_fd, "link").unwrap()

    @p1.path_symlink("target", dir_fd, "symlink").unwrap()

    @p1.check(
      @p1.path_link(dir_fd, 0, "file", dir_fd, "symlink").unwrap_err() ==
      @p1.ERRNO_EXIST,
    )
    @p1.path_unlink_file(dir_fd, "symlink").unwrap()

    @p1.path_symlink("target", dir_fd, "symlink").unwrap()

    @p1.check(
      @p1.path_link(
        dir_fd,
        @p1.LOOKUPFLAGS_SYMLINK_FOLLOW,
        "symlink",
        dir_fd,
        "link",
      ).unwrap_err() ==
      @p1.ERRNO_INVAL,
    )

    @p1.path_unlink_file(dir_fd, "file").unwrap()
  }
}
