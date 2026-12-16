///|
/// Two native value slots retained by a Store global.
pub type NativeGlobalCell

///|
#borrow(cells)
pub extern "c" fn entry_cells_address(cells : FixedArray[Int64]) -> Int64 = "wasmoon_entry_cells_address"

///|
extern "c" fn alloc_global_cell() -> NativeGlobalCell = "wasmoon_new_global_cell"

///|
pub fn NativeGlobalCell::try_alloc() -> NativeGlobalCell? {
  let cell = alloc_global_cell()
  if cell.address() == 0L {
    None
  } else {
    Some(cell)
  }
}

///|
#borrow(self)
pub extern "c" fn NativeGlobalCell::address(self : NativeGlobalCell) -> Int64 = "wasmoon_global_cell_address"

///|
fn NativeGlobalCell::slots(self : NativeGlobalCell) -> Int64 {
  let base = self.address()
  guard base != 0L else { abort("closed native global") }
  base
}

///|
pub fn NativeGlobalCell::write(
  self : NativeGlobalCell,
  low : Int64,
  high : Int64,
) -> Unit {
  let base = self.slots()
  c_jit_write_i64(base, low)
  c_jit_write_i64(base + 8L, high)
}

///|
pub fn NativeGlobalCell::low(self : NativeGlobalCell) -> Int64 {
  c_jit_read_i64(self.slots())
}

///|
pub fn NativeGlobalCell::high(self : NativeGlobalCell) -> Int64 {
  c_jit_read_i64(self.slots() + 8L)
}

///|
#borrow(self)
pub extern "c" fn NativeGlobalCell::close(self : NativeGlobalCell) -> Unit = "wasmoon_close_global_cell"

///|
#borrow(self)
pub extern "c" fn NativeGlobalCell::storage(
  self : NativeGlobalCell,
) -> FixedArray[Int64] = "wasmoon_global_cell_storage"
