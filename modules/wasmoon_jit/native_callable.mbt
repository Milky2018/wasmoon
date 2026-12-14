///|
#borrow(context)
#owned(ranges)
extern "c" fn set_local_code_ranges(
  context : JITContext,
  ranges : FixedArray[Int64],
) -> Unit = "wasmoon_set_local_code_ranges"

///|
pub fn NativeJITContext::set_code_ranges(
  self : NativeJITContext,
  ranges : FixedArray[Int64],
) -> Unit {
  set_local_code_ranges(self.handle, ranges)
}

///|
pub using @callable {type NativeCallableRegistry}

///|
extern "c" fn imported_code_ids(entry : Int64) -> FixedArray[Int64] = "wasmoon_imported_code_ids"

///|
#borrow(context)
#owned(ranges, reachable)
extern "c" fn register_linked_code(
  context : JITContext,
  ranges : FixedArray[Int64],
  start : Int64,
  size : Int32,
  reachable : FixedArray[Int64],
) -> NativeTrapCode = "wasmoon_register_linked_code"

///|
/// Record the transitive direct imports while their instance-bound entries are live.
pub fn NativeCallableBatch::register_linked_code(
  self : NativeCallableBatch,
  ranges : FixedArray[Int64],
  imports : Array[Int64],
) -> NativeTrapCode {
  let ids : Map[Int64, Unit] = Map([])
  for entry in imports {
    for id in imported_code_ids(entry) {
      ids[id] = ()
    }
  }
  let keys = ids.keys().collect()
  // Slot zero is assigned the new installation identity by the native registry.
  let reachable = FixedArray::makei(keys.length() + 1, i => {
    if i == 0 {
      0L
    } else {
      keys[i - 1]
    }
  })
  let (start, size) = match self.entry {
    Some(batch) => (batch.entry_address(), batch.code_size())
    None => (0L, 0)
  }
  register_linked_code(self.context.handle, ranges, start, size, reachable)
}

///|
/// Membership of an installed module in its Store's native trap lookup.
pub type NativeTrapCode

///|
/// Withdraw on the registering thread before closing the executable mappings.
#borrow(self)
pub extern "c" fn NativeTrapCode::unregister(self : NativeTrapCode) -> Unit = "wasmoon_unregister_trap_code"

///|
#borrow(context, view)
#owned(ranges)
extern "c" fn register_code_ranges(
  context : JITContext,
  view : @callable.NativeCallableView,
  ranges : FixedArray[Int64],
) -> NativeTrapCode = "wasmoon_register_trap_code"

///|
pub fn NativeJITContext::register_trap_code(
  self : NativeJITContext,
  registry : NativeCallableRegistry,
  ranges : FixedArray[Int64],
) -> NativeTrapCode {
  register_code_ranges(self.handle, registry.native_view(), ranges)
}

///|
#borrow(context)
extern "c" fn context_address(context : JITContext) -> Int64 = "wasmoon_jit_context_ptr"

///|
fn bound_entry_bytes(
  context : Int64,
  target : Int64,
) -> Array[Byte] raise JitInstallError {
  let arch = host_native_target() catch {
    error => raise PublicationFailed(message=error.to_string())
  }
  match arch {
    X64 => {
      let code = @x64_target.MachineCodeBuffer::new()
      code.x86_emit_mov_imm64(7, context)
      code.x86_emit_mov_imm64(11, target)
      code.x86_emit_jmp_r64(11)
      code.code()
    }
    AArch64 => {
      let code = @aarch64_target.MachineCodeBuffer::new()
      a64_emit_load_imm64_fixed(code, 0, context)
      a64_emit_load_imm64_fixed(code, 16, target)
      code.emit_word(@aarch64_target.encode_register_branch(16))
      code.code()
    }
  }
}

///|
/// A native entry bound to the instance environment that owns its code.
/// The leaf trampoline preserves all guest arguments and tail-call stack usage.
pub struct NativeCallable {
  context : NativeJITContext
  entry : InstalledTrampoline
}

///|
pub fn NativeJITContext::bind_callable(
  self : NativeJITContext,
  target : Int64,
) -> NativeCallable raise JitInstallError {
  guard target != 0L else { raise TrampolineAllocationFailed(code_size=0) }
  let code = bound_entry_bytes(context_address(self.handle), target)
  let entry = JitCodeInstaller(fn(_) { None }).install_trampoline_bytes(code)
  { context: self, entry, }
}

///|
pub fn NativeCallable::entry_address(self : NativeCallable) -> Int64 {
  self.context |> ignore
  self.entry.entry_address()
}

///|
pub fn NativeCallable::release(self : NativeCallable) -> Unit {
  self.entry.release()
}

///|
/// One immutable installation of leaf context bindings. Entry addresses are
/// valid only while this owner is retained and unreleased. The caller must
/// finish every invocation before release, as with a standalone NativeCallable.
struct NativeCallableBatch {
  context : NativeJITContext
  entry : InstalledTrampoline?
  offsets : FixedArray[Int32]
}

///|
/// Preserve the standalone binding ABI while publishing all entries together.
/// No executable page is shared with another batch or modified after publication.
/// Target code is borrowed and must outlive these bindings, as with bind_callable.
pub fn NativeJITContext::bind_callables(
  self : NativeJITContext,
  targets : Array[Int64],
  code_quota~ : @jit_ffi.Quota? = None,
) -> NativeCallableBatch raise JitInstallError {
  let offsets = FixedArray::make(targets.length(), -1)
  let context = context_address(self.handle)
  let code : Array[Byte] = []
  for index, target in targets {
    if target == 0L {
      continue
    }
    let bytes = bound_entry_bytes(context, target)
    offsets[index] = append_trampoline_bytes(code, bytes)
  }
  let entry = if code.is_empty() {
    None
  } else {
    Some(
      JitCodeInstaller(fn(_) { None }, code_quota~).install_trampoline_bytes(
        code,
      ),
    )
  }
  { context: self, entry, offsets, }
}

///|
/// Return zero for an absent/out-of-range entry or a released installation.
pub fn NativeCallableBatch::entry_address(
  self : NativeCallableBatch,
  index : Int32,
) -> Int64 {
  self.context |> ignore
  guard index >= 0 &&
    index < self.offsets.length() &&
    self.offsets[index] >= 0 &&
    self.entry is Some(entry) else {
    return 0L
  }
  let base = entry.entry_address()
  if base == 0L {
    0L
  } else {
    base + self.offsets[index].to_int64()
  }
}

///|
/// Release the complete installation once all of its callers are finished.
pub fn NativeCallableBatch::release(self : NativeCallableBatch) -> Unit {
  if self.entry is Some(entry) {
    entry.release()
  }
}

///|
/// Bind shared Store identities with this instance's local type and tag maps.
pub fn NativeJITContext::bind_callable_registry(
  self : NativeJITContext,
  registry : NativeCallableRegistry,
  local_types : Array[Int32],
  tags : Array[Int32],
  functions~ : Array[Int32] = [],
) -> Unit {
  let tag_addresses = FixedArray::makei(tags.length(), i => tags[i])
  self.handle.bind_callable_registry_snapshot(
    registry,
    local_types[:],
    tag_addresses,
    FixedArray::makei(functions.length(), i => functions[i]),
  )
}

///|
/// Install an independent callable view for a standalone context.
pub fn NativeJITContext::set_callable_types(
  self : NativeJITContext,
  local_types : Array[Int32],
  parents : Array[Int32],
  entries : Array[(Int64, Int32)],
  tags : Array[Int32],
) -> Unit {
  let registry = NativeCallableRegistry()
  registry.replace(parents, entries)
  self.bind_callable_registry(registry, local_types, tags)
}
