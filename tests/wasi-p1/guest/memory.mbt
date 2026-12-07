///|
pub fn buffer(size : Int32) -> FixedArray[Byte] {
  FixedArray::make(size, 0)
}

///|
#borrow(bytes)
extern "wasm" fn address(bytes : FixedArray[Byte]) -> Int32 =
  #|(func (param i32) (result i32) local.get 0)

///|
pub fn i32(bytes : FixedArray[Byte], pos : Int32) -> Int32 {
  bytes[pos].to_int() |
  (bytes[pos + 1].to_int() << 8) |
  (bytes[pos + 2].to_int() << 16) |
  (bytes[pos + 3].to_int() << 24)
}

///|
pub fn i64(bytes : FixedArray[Byte], pos : Int32) -> Int64 {
  (i32(bytes, pos + 4).to_int64() << 32) |
  (i32(bytes, pos).to_int64() & 0xffffffffL)
}

///|
#derive(Eq)
pub(all) struct FileStat {
  dev : Int64
  ino : Int64
  filetype : Int32
  nlink : Int64
  size : Int64
  atim : Int64
  mtim : Int64
  ctim : Int64
}

///|
fn file_stat(b : FixedArray[Byte]) -> FileStat {
  {
    dev: i64(b, 0),
    ino: i64(b, 8),
    filetype: b[16].to_int(),
    nlink: i64(b, 24),
    size: i64(b, 32),
    atim: i64(b, 40),
    mtim: i64(b, 48),
    ctim: i64(b, 56),
  }
}

///|
#derive(Eq)
pub(all) struct FdStat {
  fs_filetype : Int32
  fs_flags : Int32
  fs_rights_base : Int64
  fs_rights_inheriting : Int64
}

///|
fn fd_stat(b : FixedArray[Byte]) -> FdStat {
  {
    fs_filetype: b[0].to_int(),
    fs_flags: b[2].to_int() | (b[3].to_int() << 8),
    fs_rights_base: i64(b, 8),
    fs_rights_inheriting: i64(b, 16),
  }
}
