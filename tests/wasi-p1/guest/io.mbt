// The vectors and their payload share one live allocation across the host call.

///|
pub fn transfer(
  fd : Int32,
  buffers : Array[FixedArray[Byte]],
  write~ : Bool,
  flags~ : Int32 = 0,
  offset? : Int64,
) -> Result[Int32, Int32] {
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
    for j = 0; j < b.length(); j = j + 1 {
      table[cursor + j] = b[j]
    }
    cursor += b.length()
  }
  let r = transfer_iovecs(fd, table, buffers.length(), write~, offset?, flags~)
  if !write {
    cursor = header
    for b in buffers {
      for j = 0; j < b.length(); j = j + 1 {
        b[j] = table[cursor + j]
      }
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
  for ;; {
    let result = match (write, offset) {
      (true, None) => fd_write(fd, table, count)
      (false, None) => fd_read(fd, table, count)
      (true, Some(pos)) => fd_pwrite(fd, table, count, pos)
      (false, Some(pos)) => fd_pread(fd, table, count, pos)
    }
    if result != Err(ERRNO_AGAIN) ||
      offset is Some(_) ||
      (flags & FDFLAGS_NONBLOCK) == 0 {
      break result
    }
    let subscription : Subscription = if write {
      Write(0, fd)
    } else {
      Read(0, fd)
    }
    match poll([subscription]) {
      Err(errno) => break Err(errno)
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
