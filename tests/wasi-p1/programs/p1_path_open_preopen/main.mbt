///|
fn main {
  let n = @p1.fd_prestat_get(3).unwrap().unwrap()
  @p1.fd_prestat_dir_name(3, @p1.buffer(n), n).unwrap()
  let st = @p1.fd_fdstat_get(3).unwrap()
  let base = @p1.RIGHTS_PATH_CREATE_DIRECTORY |
    @p1.RIGHTS_PATH_CREATE_FILE |
    @p1.RIGHTS_PATH_LINK_SOURCE |
    @p1.RIGHTS_PATH_LINK_TARGET |
    @p1.RIGHTS_PATH_OPEN |
    @p1.RIGHTS_FD_READDIR |
    @p1.RIGHTS_PATH_READLINK |
    @p1.RIGHTS_PATH_RENAME_SOURCE |
    @p1.RIGHTS_PATH_RENAME_TARGET |
    @p1.RIGHTS_PATH_SYMLINK |
    @p1.RIGHTS_PATH_REMOVE_DIRECTORY |
    @p1.RIGHTS_PATH_UNLINK_FILE |
    @p1.RIGHTS_PATH_FILESTAT_GET |
    @p1.RIGHTS_PATH_FILESTAT_SET_TIMES |
    @p1.RIGHTS_FD_FILESTAT_GET |
    @p1.RIGHTS_FD_FILESTAT_SET_TIMES
  let inh = base |
    @p1.RIGHTS_FD_DATASYNC |
    @p1.RIGHTS_FD_READ |
    @p1.RIGHTS_FD_SEEK |
    @p1.RIGHTS_FD_FDSTAT_SET_FLAGS |
    @p1.RIGHTS_FD_SYNC |
    @p1.RIGHTS_FD_TELL |
    @p1.RIGHTS_FD_WRITE |
    @p1.RIGHTS_FD_ADVISE |
    @p1.RIGHTS_FD_ALLOCATE |
    @p1.RIGHTS_FD_FILESTAT_GET |
    @p1.RIGHTS_FD_FILESTAT_SET_SIZE |
    @p1.RIGHTS_FD_FILESTAT_SET_TIMES |
    @p1.RIGHTS_POLL_FD_READWRITE
  @p1.check((st.fs_rights_base & base) == base)
  @p1.check((st.fs_rights_inheriting & inh) == inh)
  ignore(
    @p1.path_open(3, 0, ".", 0, st.fs_rights_base, st.fs_rights_inheriting, 0).unwrap(),
  )
  ignore(@p1.path_open(3, 0, ".", 0, 0, 0, 0).unwrap())
  ignore(@p1.path_open(3, 0, ".", @p1.OFLAGS_DIRECTORY, 0, 0, 0).unwrap())
  ignore(
    @p1.path_open(3, 0, ".", @p1.OFLAGS_DIRECTORY, @p1.RIGHTS_FD_READ, 0, 0).unwrap(),
  )
  @p1.check(
    @p1.path_open(
      3,
      0,
      ".",
      @p1.OFLAGS_DIRECTORY,
      @p1.RIGHTS_FD_READ | @p1.RIGHTS_FD_WRITE,
      0,
      0,
    ) ==
    Err(@p1.ERRNO_ISDIR),
  )
}
