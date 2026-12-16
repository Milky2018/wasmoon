///|
/// Store function addresses are nonnegative, dense indices. Reserve a
/// separate bridge selector for the resolver within a Nova instance.
pub const NOVA_RESOLVE : Int32 = 0x7fffffff

///|
pub struct NativeEntryTable {
  priv first : Int32
  priv cells : FixedArray[Int64]
  priv targets : FixedArray[Int64]
  priv runtime : RuntimeSymbolResolver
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
  {
    first,
    cells,
    targets: FixedArray::make(count, 0L),
    bridge,
    slow,
    arm,
    runtime: RuntimeSymbolResolver::with_wasmoon_runtime_symbols(),
  }
}

///|
/// The VMContext table remains the source of instance-bound funcrefs.
/// Only direct calls within this instance can bypass those bindings.
fn NativeEntryTable::bind(
  self : NativeEntryTable,
  batch : NativeCallableBatch,
) -> Unit {
  for i in 0..<self.targets.length() {
    self.targets[i] = batch.entry_address(i)
  }
}

///|
/// Keep an unresolved edge mutable even if the caller reaches its final
/// tier first. A final recursive edge can bind to the image being installed.
pub fn NativeEntryTable::install(
  self : NativeEntryTable,
  compiler : @compiler.NovaCompiler,
  index : Int32,
  heat~ : (Int64, Int32)?,
  optimize~ : Bool,
  code_quota~ : @jit_ffi.Quota?,
) -> InstalledCode raise Error {
  let slots = @jit_ffi.entry_cells_address(self.targets)
  let artifact = compiler.compile_entry(
    index,
    heat~,
    optimize~,
    call_slot=Some(fn(i) {
      if i < self.first ||
        (i == index && heat is None) ||
        self.cells[2 * i + 1] < 0L {
        None
      } else {
        Some(slots + 8L * i.to_int64())
      }
    }),
  )
  let loaded = verify_compiled_jit_artifact(artifact)
  // Only imports and final bodies have symbolic edges. Mutable callees
  // use slots, so no cached binding can go stale after a promotion.
  let runtime = self.runtime
  for imp in artifact.imports {
    runtime.add_symbol(imp.symbol.name, self.targets[imp.function_index])
  }
  let installer = JitCodeInstaller(
    fn(target) {
      match target {
        External(symbol) => runtime.resolve(symbol.name)
        _ => None
      }
    },
    code_quota~,
  )
  installer.install(loaded.verified)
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
  if budget < 0L {
    self.targets[index] = body
  }
}

///|
pub fn NativeEntryTable::release(self : NativeEntryTable) -> Unit {
  self.slow.release()
  self.bridge.release()
}
