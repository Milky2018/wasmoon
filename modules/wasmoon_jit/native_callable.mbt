///|
pub fn NativeJITContext::set_code_ranges(
  self : NativeJITContext,
  ranges : FixedArray[Int64],
) -> Unit {
  self.handle.set_local_code_ranges(ranges)
}

///|
pub using @callable {type NativeCallableRegistry}

///|
pub using @jit_ffi {type NativeTrapCode, type TrapSymbols}

///|
/// Record the transitive direct imports while their instance-bound entries are live.
pub fn NativeCallableBatch::register_linked_code(
  self : NativeCallableBatch,
  ranges : FixedArray[Int64],
  imports : Array[Int64],
) -> NativeTrapCode {
  let (start, size) = match self.entry {
    Some(batch) => (batch.entry_address(), batch.code_size())
    None => (0L, 0)
  }
  self.context.handle.register_linked_code(ranges, start, size, imports)
}

///|
pub fn NativeJITContext::register_trap_code(
  self : NativeJITContext,
  registry : NativeCallableRegistry,
  ranges : FixedArray[Int64],
) -> NativeTrapCode {
  self.handle.register_trap_code(registry, ranges)
}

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
  code_quota~ : @jit_ffi.Quota? = None,
) -> NativeCallable raise JitInstallError {
  guard target != 0L else { raise TrampolineAllocationFailed(code_size=0) }
  let code = bound_entry_bytes(self.handle.address(), target)
  let entry = JitCodeInstaller(fn(_) { None }, code_quota~).install_trampoline_bytes(
    code,
  )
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
  entries : NativeEntryTable?
  entry : InstalledTrampoline?
  offsets : FixedArray[Int32]
}

///|
fn push_u32_le(code : Array[Byte], word : UInt32) -> Unit {
  code.push((word & 0xffU).to_byte())
  code.push(((word >> 8) & 0xffU).to_byte())
  code.push(((word >> 16) & 0xffU).to_byte())
  code.push(((word >> 24) & 0xffU).to_byte())
}

///|
fn append_bound_entry_fast(
  code : Array[Byte],
  arch : NativeTarget,
  template : Array[Byte],
  target : Int64,
) -> Int32 raise JitInstallError {
  let entry_len = template.length()
  let start_64 = (code.length().to_int64() + 15L) & -16L
  if start_64 + entry_len.to_int64() > 2147483647L {
    raise TrampolineAllocationFailed(code_size=entry_len)
  }
  let start = start_64.to_int()
  while code.length() < start {
    code.push(b'\x00')
  }
  match arch {
    X64 => {
      for i in 0..<12 {
        code.push(template[i])
      }
      for shift in 0..<8 {
        code.push(((target >> (8 * shift)) & 0xffL).to_int().to_byte())
      }
      for i in 20..<entry_len {
        code.push(template[i])
      }
    }
    AArch64 => {
      for i in 0..<16 {
        code.push(template[i])
      }
      for index in 0..<4 {
        let imm16 = ((target >> (16 * index)) & 0xffffL)
          .to_int()
          .reinterpret_as_uint()
        push_u32_le(
          code,
          @aarch64_target.encode_move_wide(
            W64,
            if index == 0 {
              Movz
            } else {
              Movk
            },
            16,
            index,
            imm16,
          ),
        )
      }
      for i in 32..<entry_len {
        code.push(template[i])
      }
    }
  }
  start
}

///|
/// Preserve the standalone binding ABI while publishing all entries together.
/// No executable page is shared with another batch or modified after publication.
/// Target code is borrowed and must outlive these bindings, as with bind_callable.
pub fn NativeJITContext::bind_callables(
  self : NativeJITContext,
  targets : Array[Int64],
  entries~ : NativeEntryTable? = None,
  callable_mask~ : ReadOnlyArray[Bool]? = None,
  code_quota~ : @jit_ffi.Quota? = None,
) -> NativeCallableBatch raise JitInstallError {
  let offsets = FixedArray::make(targets.length(), -1)
  let context = self.handle.address()
  let mut active_count = 0
  for index, target in targets {
    if target == 0L {
      continue
    }
    if entries is None &&
      callable_mask is Some(mask) &&
      index < mask.length() &&
      !mask[index] {
      continue
    }
    active_count += 1
  }
  let code : Array[Byte] = match entries {
    Some(table) => table.stubs(context, offsets)
    None => Array(capacity=active_count * 48)
  }
  if active_count > 0 {
    let arch = host_native_target() catch {
      error => raise PublicationFailed(message=error.to_string())
    }
    let template = bound_entry_bytes(context, 0L)
    for index, target in targets {
      if target == 0L {
        continue
      }
      if entries is None &&
        callable_mask is Some(mask) &&
        index < mask.length() &&
        !mask[index] {
        continue
      }
      offsets[index] = append_bound_entry_fast(code, arch, template, target)
    }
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
  let batch = NativeCallableBatch::{ context: self, entry, offsets, entries, }
  if entries is Some(table) {
    guard self.handle.bind_nova(table.cells, table.targets) else {
      batch.release()
      raise PublicationFailed(message="invalid or duplicate Nova binding")
    }
    table.bind(batch)
  }
  batch
}

///|
/// Return zero for an absent/out-of-range entry or a released installation.
pub fn NativeCallableBatch::entry_address(
  self : NativeCallableBatch,
  index : Int32,
) -> Int64 {
  self.context |> ignore
  self.entries |> ignore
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
