///|
/// Store function addresses are nonnegative, dense indices. Reserve a
/// separate bridge selector for the resolver within a Nova instance.
pub const NOVA_RESOLVE : Int32 = 0x7fffffff

///|
/// Only absolute relocations are needed before packing stubs into a batch.
fn link_nova_stub(
  stub : @code_object.UnlinkedCodeObject,
  symbols : Map[String, Int64],
) -> Array[Byte] raise Error {
  fn resolve(target : @code_object.RelocationTarget) -> Int64? {
    match target {
      External(symbol) => symbols.get(symbol.name)
      _ => None
    }
  }
  match stub.architecture() {
    AArch64 => @aarch64_target.prepare_aarch64_link(stub).link(0L, resolve)
    X64 => @x64_target.prepare_x64_link(stub).link(0L, resolve)
  }
}

///|
pub struct NativeEntryTable {
  priv first : Int32
  priv cells : FixedArray[Int64]
  priv targets : FixedArray[Int64]
  priv callers : Map[Int32, Array[(InstalledCode, FixedArray[Int32])]]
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
  let bytes = build_hostcall_import_bytes(
    [I32, I32],
    [I64],
    NOVA_RESOLVE,
    target,
  ) catch {
    e => raise PublicationFailed(message=e.to_string())
  }
  let installer = JitCodeInstaller(fn(_) { None }, code_quota~)
  let bridge = installer.install_trampoline_bytes(bytes)
  errdefer bridge.release()
  let arm = target is AArch64
  let resolver = link_nova_stub(@nova.resolver_stub(arm), {
    "nova.bridge": bridge.entry_address(),
  }) catch {
    e => raise PublicationFailed(message=e.to_string())
  }
  let slow = installer.install_trampoline_bytes(resolver)
  let cells = FixedArray::make(count * 2, 0L)
  let runtime = RuntimeSymbolResolver::with_wasmoon_runtime_symbols()
  runtime.add_symbol("nova.bridge", bridge.entry_address())
  {
    first,
    cells,
    targets: FixedArray::make(count, 0L),
    callers: Map([]),
    bridge,
    slow,
    arm,
    runtime,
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
/// Baseline callers follow mutable slots. Optimized callers link directly to
/// either the stable stub or the final entry. OSR recursion keeps its slot
/// because the private continuation has a different signature.
pub fn NativeEntryTable::install(
  self : NativeEntryTable,
  compiler : @compiler.NovaCompiler,
  index : Int32,
  budget~ : Int32?,
  optimize~ : Bool,
  osr_ordinal~ : Int32 = 0,
  code_quota~ : @jit_ffi.Quota?,
) -> InstalledCode raise Error {
  // OSR branches before storing the exhausted counter. Leave a nested
  // promotion's -1 intact and request an ordinary promotion on reentry.
  if osr_ordinal != 0 &&
    self.has_body(index) is Some(true) &&
    self.cells[2 * index + 1] > 0L {
    self.cells[2 * index + 1] = 0L
  }
  let artifact = compiler.compile_entry(
    index,
    budget~,
    optimize~,
    osr_ordinal~,
    mutable_callee=Some(fn(i) {
      !optimize &&
      i >= self.first &&
      !(i == index && budget is None) &&
      self.cells[2 * i + 1] >= 0L
    }),
  )
  // This image is owned by the installer and never escapes to an artifact
  // client. Verify it in place. The publisher registers this body's safepoints
  // directly, so a module-sized PreparedSafepoints table would be redundant.
  let compatibility = jit_artifact_compatibility(artifact.manifest)
  compatibility.runtime_symbols.push(ExternalSymbol("nova.bridge"))
  let loaded = @artifact_loader.verify_artifact(artifact, compatibility)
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
  let image = installer.install(loaded)
  if optimize && !artifact.imports.is_empty() {
    // Group by callee so promotion requires one write window per caller.
    let sites : Map[Int32, Array[Int32]] = Map([])
    for r in artifact.functions[0].relocations {
      guard r.kind is (AArch64Call26 | AArch64Jump26 | X64PcRelative32) &&
        r.addend == 0L &&
        r.target is Code(symbol) &&
        @artifact.parse_default_wasm_func_symbol(symbol.name) is Some(i) &&
        i >= self.first &&
        i != index &&
        self.cells[2 * i + 1] >= 0L else {
        continue
      }
      sites.get_or_init(i, () => []).push(r.offset)
    }
    for i, offsets in sites {
      self.callers
      .get_or_init(i, () => [])
      .push((image, FixedArray::from_array(offsets)))
    }
  }
  image
}

///|
fn NativeEntryTable::stubs(
  self : NativeEntryTable,
  context : Int64,
  offsets : FixedArray[Int32],
) -> Array[Byte] raise JitInstallError {
  link_nova_stub(@nova.entry_stubs(self.arm, self.first, offsets), {
    "nova.context": context,
    "nova.slow": self.slow.entry_address(),
  }) catch {
    e => raise PublicationFailed(message=e.to_string())
  }
}

///|
pub fn NativeEntryTable::has_body(
  self : NativeEntryTable,
  index : Int32,
) -> Bool? {
  guard index >= self.first && index < self.cells.length() / 2 else {
    return None
  }
  Some(self.cells[index * 2] != 0L)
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
    let stub = self.targets[index]
    self.targets[index] = body
    if self.callers.get(index) is Some(callers) {
      self.callers.remove(index)
      for (caller, offsets) in callers {
        caller.retarget_nova_calls(offsets, stub, body)
      }
    }
  }
}

///|
pub fn NativeEntryTable::release(self : NativeEntryTable) -> Unit {
  self.callers.clear()
  self.slow.release()
  self.bridge.release()
}
