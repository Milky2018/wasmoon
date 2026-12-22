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
/// Only a final local body has a negative budget. Baseline bodies still
/// dispatch through the entry stub, even after their budget reaches zero.
fn NativeEntryTable::is_mutable_callee(
  self : NativeEntryTable,
  index : Int32,
) -> Bool {
  index >= self.first && self.cells[2 * index + 1] >= 0L
}

///|
/// Keep an unresolved edge mutable even if the caller reaches its final
/// tier first. A final recursive edge can bind to the image being installed.
pub fn NativeEntryTable::install(
  self : NativeEntryTable,
  compiler : @compiler.NovaCompiler,
  index : Int32,
  budget~ : Int32?,
  optimize~ : Bool,
  osr_ordinal~ : Int32 = 0,
  cache~ : TieredCache? = None,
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
      !(i == index && budget is None) && self.is_mutable_callee(i)
    }),
  )
  let image = self.install_image(artifact, optimize~, code_quota~)
  errdefer image.release()
  if optimize && osr_ordinal == 0 && cache is Some(c) {
    c.record(compiler, artifact)
  }
  image
}

///|
fn NativeEntryTable::install_image(
  self : NativeEntryTable,
  artifact : @artifact.Artifact,
  optimize~ : Bool,
  code_quota~ : @jit_ffi.Quota?,
) -> InstalledCode raise Error {
  // This image is owned by the installer and never escapes to an artifact
  // client. Verify it in place. The publisher registers each body's safepoints
  // directly, so a module-sized PreparedSafepoints table would be redundant.
  let compatibility = jit_artifact_compatibility(artifact.manifest)
  compatibility.runtime_symbols.push(ExternalSymbol("nova.bridge"))
  let loaded = @artifact_loader.verify_artifact(artifact, compatibility)
  // Symbolic edges bind to this instance's current targets.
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
  // Baseline and MilkIR bodies share a manifest. Only spread individual
  // optimized entries, keeping private OSR continuations page aligned.
  let offset_hint = if optimize &&
    artifact.functions.length() == 1 &&
    artifact.functions[0].entry_offset == 0 {
    artifact.functions[0].identity.function_index.reinterpret_as_uint() * 256U
  } else {
    0U
  }
  installer.install(loaded, offset_hint~)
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
    self.targets[index] = body
  }
}

///|
pub fn NativeEntryTable::release(self : NativeEntryTable) -> Unit {
  self.slow.release()
  self.bridge.release()
}
