///|
pub fn fd_close(fd : Int32) -> Result[Unit, Int32] {
  let errno = raw_fd_close(fd)
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
pub fn fd_renumber(fd : Int32, to : Int32) -> Result[Unit, Int32] {
  let errno = raw_fd_renumber(fd, to)
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
pub fn fd_prestat_dir_name(
  fd : Int32,
  name : FixedArray[Byte],
  len : Int32,
) -> Result[Unit, Int32] {
  let errno = raw_fd_prestat_dir_name(fd, name, len)
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
pub fn fd_prestat_get(fd : Int32) -> Result[Int32?, Int32] {
  let result = buffer(8)
  let errno = raw_fd_prestat_get(fd, result)
  if errno == 0 {
    Ok(if result[0] == 0 { Some(i32(result, 4)) } else { None })
  } else {
    Err(errno)
  }
}

///|
pub fn fd_fdstat_get(fd : Int32) -> Result[FdStat, Int32] {
  let result = buffer(24)
  let errno = raw_fd_fdstat_get(fd, result)
  if errno == 0 {
    Ok(fd_stat(result))
  } else {
    Err(errno)
  }
}

///|
pub fn fd_filestat_get(fd : Int32) -> Result[FileStat, Int32] {
  let result = buffer(64)
  let errno = raw_fd_filestat_get(fd, result)
  if errno == 0 {
    Ok(file_stat(result))
  } else {
    Err(errno)
  }
}

///|
pub fn fd_fdstat_set_flags(fd : Int32, flags : Int32) -> Result[Unit, Int32] {
  let errno = raw_fd_fdstat_set_flags(fd, flags)
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
pub fn fd_filestat_set_size(fd : Int32, size : Int64) -> Result[Unit, Int32] {
  let errno = raw_fd_filestat_set_size(fd, size)
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
pub fn fd_filestat_set_times(
  fd : Int32,
  atim : Int64,
  mtim : Int64,
  flags : Int32,
) -> Result[Unit, Int32] {
  let errno = raw_fd_filestat_set_times(fd, atim, mtim, flags)
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
pub fn fd_allocate(
  fd : Int32,
  offset : Int64,
  len : Int64,
) -> Result[Unit, Int32] {
  let errno = raw_fd_allocate(fd, offset, len)
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
pub fn fd_advise(
  fd : Int32,
  offset : Int64,
  len : Int64,
  advice : Int32,
) -> Result[Unit, Int32] {
  let errno = raw_fd_advise(fd, offset, len, advice)
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
pub fn fd_seek(
  fd : Int32,
  offset : Int64,
  whence : Int32,
) -> Result[Int64, Int32] {
  let result = buffer(8)
  let errno = raw_fd_seek(fd, offset, whence, result)
  if errno == 0 {
    Ok(i64(result, 0))
  } else {
    Err(errno)
  }
}

///|
pub fn fd_tell(fd : Int32) -> Result[Int64, Int32] {
  let result = buffer(8)
  let errno = raw_fd_tell(fd, result)
  if errno == 0 {
    Ok(i64(result, 0))
  } else {
    Err(errno)
  }
}

///|
pub fn fd_sync(fd : Int32) -> Result[Unit, Int32] {
  let errno = raw_fd_sync(fd)
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
pub fn fd_datasync(fd : Int32) -> Result[Unit, Int32] {
  let errno = raw_fd_datasync(fd)
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
pub fn path_open(
  fd : Int32,
  lookup : Int32,
  path : String,
  flags : Int32,
  rights : Int64,
  inheriting : Int64,
  fdflags : Int32,
) -> Result[Int32, Int32] {
  let path_bytes = @utf8.encode(path).to_fixedarray()
  let result = buffer(4)
  let errno = raw_path_open(
    fd,
    lookup,
    path_bytes,
    path_bytes.length(),
    flags,
    rights,
    inheriting,
    fdflags,
    result,
  )
  if errno == 0 {
    Ok(i32(result, 0))
  } else {
    Err(errno)
  }
}

///|
pub fn path_create_directory(fd : Int32, path : String) -> Result[Unit, Int32] {
  let path_bytes = @utf8.encode(path).to_fixedarray()
  let errno = raw_path_create_directory(fd, path_bytes, path_bytes.length())
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
pub fn path_remove_directory(fd : Int32, path : String) -> Result[Unit, Int32] {
  let path_bytes = @utf8.encode(path).to_fixedarray()
  let errno = raw_path_remove_directory(fd, path_bytes, path_bytes.length())
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
pub fn path_unlink_file(fd : Int32, path : String) -> Result[Unit, Int32] {
  let path_bytes = @utf8.encode(path).to_fixedarray()
  let errno = raw_path_unlink_file(fd, path_bytes, path_bytes.length())
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
pub fn path_rename(
  fd : Int32,
  src : String,
  to_fd : Int32,
  dst : String,
) -> Result[Unit, Int32] {
  let src_bytes = @utf8.encode(src).to_fixedarray()
  let dst_bytes = @utf8.encode(dst).to_fixedarray()
  let errno = raw_path_rename(
    fd,
    src_bytes,
    src_bytes.length(),
    to_fd,
    dst_bytes,
    dst_bytes.length(),
  )
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
pub fn path_link(
  fd : Int32,
  lookup : Int32,
  src : String,
  to_fd : Int32,
  dst : String,
) -> Result[Unit, Int32] {
  let src_bytes = @utf8.encode(src).to_fixedarray()
  let dst_bytes = @utf8.encode(dst).to_fixedarray()
  let errno = raw_path_link(
    fd,
    lookup,
    src_bytes,
    src_bytes.length(),
    to_fd,
    dst_bytes,
    dst_bytes.length(),
  )
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
pub fn path_symlink(
  src : String,
  fd : Int32,
  dst : String,
) -> Result[Unit, Int32] {
  let src_bytes = @utf8.encode(src).to_fixedarray()
  let dst_bytes = @utf8.encode(dst).to_fixedarray()
  let errno = raw_path_symlink(
    src_bytes,
    src_bytes.length(),
    fd,
    dst_bytes,
    dst_bytes.length(),
  )
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
pub fn path_readlink(
  fd : Int32,
  path : String,
  buf : FixedArray[Byte],
  len : Int32,
) -> Result[Int32, Int32] {
  let path_bytes = @utf8.encode(path).to_fixedarray()
  let result = buffer(4)
  let errno = raw_path_readlink(
    fd,
    path_bytes,
    path_bytes.length(),
    buf,
    len,
    result,
  )
  if errno == 0 {
    Ok(i32(result, 0))
  } else {
    Err(errno)
  }
}

///|
pub fn path_filestat_get(
  fd : Int32,
  lookup : Int32,
  path : String,
) -> Result[FileStat, Int32] {
  let path_bytes = @utf8.encode(path).to_fixedarray()
  let result = buffer(64)
  let errno = raw_path_filestat_get(
    fd,
    lookup,
    path_bytes,
    path_bytes.length(),
    result,
  )
  if errno == 0 {
    Ok(file_stat(result))
  } else {
    Err(errno)
  }
}

///|
pub fn path_filestat_set_times(
  fd : Int32,
  lookup : Int32,
  path : String,
  atim : Int64,
  mtim : Int64,
  flags : Int32,
) -> Result[Unit, Int32] {
  let path_bytes = @utf8.encode(path).to_fixedarray()
  let errno = raw_path_filestat_set_times(
    fd,
    lookup,
    path_bytes,
    path_bytes.length(),
    atim,
    mtim,
    flags,
  )
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
pub fn fd_readdir(
  fd : Int32,
  buf : FixedArray[Byte],
  len : Int32,
  cookie : Int64,
) -> Result[Int32, Int32] {
  let result = buffer(4)
  let errno = raw_fd_readdir(fd, buf, len, cookie, result)
  if errno == 0 {
    Ok(i32(result, 0))
  } else {
    Err(errno)
  }
}

///|
pub fn sched_yield() -> Result[Unit, Int32] {
  let errno = raw_sched_yield()
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
pub fn random_get(buf : FixedArray[Byte], len : Int32) -> Result[Unit, Int32] {
  let errno = raw_random_get(buf, len)
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
pub fn clock_time_get(id : Int32, precision : Int64) -> Result[Int64, Int32] {
  let result = buffer(8)
  let errno = raw_clock_time_get(id, precision, result)
  if errno == 0 {
    Ok(i64(result, 0))
  } else {
    Err(errno)
  }
}

///|
pub fn poll_oneoff(
  subscriptions : FixedArray[Byte],
  events : FixedArray[Byte],
  count : Int32,
) -> Result[Int32, Int32] {
  let result = buffer(4)
  let errno = raw_poll_oneoff(subscriptions, events, count, result)
  if errno == 0 {
    Ok(i32(result, 0))
  } else {
    Err(errno)
  }
}

///|
fn environ_sizes_get(
  count : FixedArray[Byte],
  size : FixedArray[Byte],
) -> Result[Unit, Int32] {
  let errno = raw_environ_sizes_get(count, size)
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
fn environ_get(
  pointers : FixedArray[Byte],
  data : FixedArray[Byte],
) -> Result[Unit, Int32] {
  let errno = raw_environ_get(pointers, data)
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
fn args_sizes_get(
  count : FixedArray[Byte],
  size : FixedArray[Byte],
) -> Result[Unit, Int32] {
  let errno = raw_args_sizes_get(count, size)
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
fn args_get(
  pointers : FixedArray[Byte],
  data : FixedArray[Byte],
) -> Result[Unit, Int32] {
  let errno = raw_args_get(pointers, data)
  if errno == 0 {
    Ok(())
  } else {
    Err(errno)
  }
}

///|
fn fd_write(
  fd : Int32,
  iovs : FixedArray[Byte],
  count : Int32,
) -> Result[Int32, Int32] {
  let result = buffer(4)
  let errno = raw_fd_write(fd, iovs, count, result)
  if errno == 0 {
    Ok(i32(result, 0))
  } else {
    Err(errno)
  }
}

///|
fn fd_read(
  fd : Int32,
  iovs : FixedArray[Byte],
  count : Int32,
) -> Result[Int32, Int32] {
  let result = buffer(4)
  let errno = raw_fd_read(fd, iovs, count, result)
  if errno == 0 {
    Ok(i32(result, 0))
  } else {
    Err(errno)
  }
}

///|
fn fd_pwrite(
  fd : Int32,
  iovs : FixedArray[Byte],
  count : Int32,
  offset : Int64,
) -> Result[Int32, Int32] {
  let result = buffer(4)
  let errno = raw_fd_pwrite(fd, iovs, count, offset, result)
  if errno == 0 {
    Ok(i32(result, 0))
  } else {
    Err(errno)
  }
}

///|
fn fd_pread(
  fd : Int32,
  iovs : FixedArray[Byte],
  count : Int32,
  offset : Int64,
) -> Result[Int32, Int32] {
  let result = buffer(4)
  let errno = raw_fd_pread(fd, iovs, count, offset, result)
  if errno == 0 {
    Ok(i32(result, 0))
  } else {
    Err(errno)
  }
}
