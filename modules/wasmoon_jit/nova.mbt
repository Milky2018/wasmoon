///|
/// Store function addresses are nonnegative, dense indices. Reserve a
/// separate bridge selector for the resolver within a Nova instance.
pub const NOVA_RESOLVE : Int32 = 0x7fffffff

///|
pub struct NativeEntryTable {
  priv first : Int32
  priv cells : FixedArray[Int64]
  priv bridge : InstalledTrampoline
  priv slow : InstalledTrampoline
  priv arm : Bool
}

///|
pub fn NativeEntryTable::new(
  first : Int32,
  count : Int32,
  code_quota~ : @jit_ffi.Quota?,
) -> NativeEntryTable raise JitInstallError {
  let target = host_native_target() catch {
    e => raise PublicationFailed(message=e.to_string())
  }
  let bytes = build_hostcall_import_bytes([I32], [], NOVA_RESOLVE, target) catch {
    e => raise PublicationFailed(message=e.to_string())
  }
  let installer = JitCodeInstaller(fn(_) { None }, code_quota~)
  let bridge = installer.install_trampoline_bytes(bytes)
  errdefer bridge.release()
  let arm = target is AArch64
  let slow = installer.install_trampoline_bytes(
    @nova.resolver_stub(arm, bridge.entry_address()),
  )
  let cells = FixedArray::make(count * 2, 0L)
  { first, cells, bridge, slow, arm, }
}

///|
fn NativeEntryTable::stubs(
  self : NativeEntryTable,
  context : Int64,
  offsets : FixedArray[Int32],
) -> Array[Byte] raise JitInstallError {
  @nova.entry_stubs(
    self.arm,
    context,
    @jit_ffi.entry_cells_address(self.cells),
    self.first,
    offsets,
    self.slow.entry_address(),
  ) catch {
    e => raise PublicationFailed(message=e.to_string())
  }
}

///|
pub fn NativeEntryTable::cell(
  self : NativeEntryTable,
  index : Int32,
) -> (Int64, Bool)? {
  guard index >= self.first && index < self.cells.length() / 2 else {
    return None
  }
  Some(
    (
      @jit_ffi.entry_cells_address(self.cells) + 16L * index.to_int64(),
      self.cells[index * 2] != 0L,
    ),
  )
}

///|
pub fn NativeEntryTable::publish(
  self : NativeEntryTable,
  index : Int32,
  body : Int64,
  budget : Int64,
) -> Unit {
  self.cells[2 * index] = body
  self.cells[2 * index + 1] = budget
}

///|
pub fn NativeEntryTable::release(self : NativeEntryTable) -> Unit {
  self.slow.release()
  self.bridge.release()
}
