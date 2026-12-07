// The vectors and their payload share one live allocation across the host call.

///|
pub fn pack_iovecs(buffers : Array[FixedArray[Byte]]) -> FixedArray[Byte] {
  let header = 8 * buffers.length()
  let size = buffers.fold(init=header, (n, b) => n + b.length())
  let table = buffer(size)
  let mut cursor = header
  for i, b in buffers {
    table.unsafe_write_uint32_le(
      i * 8,
      (address(table) + cursor).reinterpret_as_uint(),
    )
    table.unsafe_write_uint32_le(i * 8 + 4, b.length().reinterpret_as_uint())
    b.blit_to(table, dst_offset=cursor, len=b.length())
    cursor += b.length()
  }
  table
}

///|
pub fn transfer(
  fd : Int32,
  buffers : Array[FixedArray[Byte]],
  write~ : Bool,
  flags~ : Int32 = 0,
  offset? : Int64,
) -> Result[Int32, Int32] {
  let table = pack_iovecs(buffers)
  let r = transfer_iovecs(fd, table, buffers.length(), write~, offset?, flags~)
  if !write {
    let mut cursor = 8 * buffers.length()
    for b in buffers {
      table.blit_to(b, src_offset=cursor, len=b.length())
      cursor += b.length()
    }
  }
  r
}

///|
pub fn transfer_iovecs(
  fd : Int32,
  table : FixedArray[Byte],
  count : Int32,
  write~ : Bool,
  offset? : Int64,
  flags~ : Int32 = 0,
) -> Result[Int32, Int32] {
  let result = buffer(4)
  let errno = transfer_iovecs_into(
    fd,
    table,
    count,
    result,
    write~,
    offset?,
    flags~,
  )
  if errno == 0 {
    Ok(i32(result, 0))
  } else {
    Err(errno)
  }
}

///|
pub fn transfer_iovecs_into(
  fd : Int32,
  table : FixedArray[Byte],
  count : Int32,
  result : FixedArray[Byte],
  write~ : Bool,
  offset? : Int64,
  flags~ : Int32 = 0,
) -> Int32 {
  for ;; {
    let errno = match (write, offset) {
      (true, None) => raw_fd_write(fd, table, count, result)
      (false, None) => raw_fd_read(fd, table, count, result)
      (true, Some(pos)) => raw_fd_pwrite(fd, table, count, pos, result)
      (false, Some(pos)) => raw_fd_pread(fd, table, count, pos, result)
    }
    if errno != ERRNO_AGAIN ||
      offset is Some(_) ||
      (flags & FDFLAGS_NONBLOCK) == 0 {
      break errno
    }
    let subscription : Subscription = if write {
      Write(0, fd)
    } else {
      Read(0, fd)
    }
    match poll([subscription]) {
      Err(errno) => break errno
      Ok(events) => check(events.length() == 1)
    }
  }
}

///|
pub fn write(
  fd : Int32,
  bytes : Bytes,
  flags~ : Int32 = 0,
) -> Result[Int32, Int32] {
  transfer(fd, [bytes.to_fixedarray()], write=true, flags~)
}

///|
pub fn read(fd : Int32, n : Int32, flags~ : Int32 = 0) -> Result[Bytes, Int32] {
  let b = buffer(n)
  transfer(fd, [b], write=false, flags~).map(count => {
    Bytes::from_array(b[:count])
  })
}

// Run the same scatter/gather assertions with explicit offsets or the descriptor cursor.

///|
pub fn check_vector_io(
  fd : Int32,
  positioned~ : Bool,
  flags~ : Int32 = 0,
) -> Unit {
  fn at(pos : Int32) -> Int64? {
    if positioned {
      Some(pos.to_int64())
    } else {
      ignore(fd_seek(fd, pos.to_int64(), WHENCE_SET).unwrap())
      None
    }
  }
  let original = b"\x00\x01\x02\x03"
  check(
    transfer(
      fd,
      [original.to_fixedarray()],
      write=true,
      offset?=if positioned { Some(0L) } else { None },
      flags~,
    ).unwrap() ==
    4,
  )
  let all = buffer(4)
  check(transfer(fd, [all], write=false, offset?=at(0), flags~).unwrap() == 4)
  check(Bytes::from_array(all) == original)
  if !positioned {
    ignore(fd_seek(fd, 0, WHENCE_SET).unwrap())
  }
  let mut written = 0
  while written < 4 {
    let parts = if written < 2 {
      [
        original[written:written + 2].to_fixedarray(),
        original[written + 2:].to_fixedarray(),
      ]
    } else {
      [original[written:].to_fixedarray()]
    }
    let n = transfer(
      fd,
      parts,
      write=true,
      offset?=if positioned { Some(written.to_int64()) } else { None },
      flags~,
    ).unwrap()
    check(n > 0)
    written += n
  }
  check(written == 4)
  if !positioned {
    ignore(fd_seek(fd, 0, WHENCE_SET).unwrap())
  }
  let mut count = 0
  while true {
    let a = buffer(2)
    let b = buffer(2)
    let n = transfer(
      fd,
      [a, b],
      write=false,
      offset?=if positioned { Some(count.to_int64()) } else { None },
      flags~,
    ).unwrap()
    if n == 0 {
      break
    }
    let chunk = Bytes::from_array(a) + Bytes::from_array(b)
    check(original[count:count + n] == chunk[:n])
    count += n
  }
  check(count == 4)
  let tail = buffer(4)
  check(transfer(fd, [tail], write=false, offset?=at(2), flags~).unwrap() == 2)
  check(Bytes::from_array(tail) == b"\x02\x03\x00\x00")
  check(
    transfer(
      fd,
      [b"\x01\x00".to_fixedarray()],
      write=true,
      offset?=at(2),
      flags~,
    ).unwrap() ==
    2,
  )
  let final_read = buffer(4)
  check(
    transfer(fd, [final_read], write=false, offset?=at(0), flags~).unwrap() == 4,
  )
  check(Bytes::from_array(final_read) == b"\x00\x01\x01\x00")
}
