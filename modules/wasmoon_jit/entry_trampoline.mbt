///|
pub fn entry_trampoline_value_type_code(ty : @types.ValueType) -> Int32 {
  match ty {
    I32 => 0
    I64 => 1
    F32 => 2
    F64 => 3
    V128 => 4
    FuncRef
    | ExternRef
    | RefFunc
    | RefExtern
    | RefFuncTyped(_)
    | RefNullFuncTyped(_)
    | ContRef
    | RefCont
    | RefContTyped(_)
    | RefNullContTyped(_)
    | NullContRef
    | RefNoCont
    | AnyRef
    | ExnRef
    | NullRef
    | NullFuncRef
    | NullExnRef
    | NullExternRef
    | RefStruct(_)
    | RefNullStruct(_)
    | RefArray(_)
    | RefNullArray(_)
    | RefAny
    | RefEq
    | RefNullEq
    | RefI31
    | RefNullI31
    | RefStructAbs
    | RefArrayAbs
    | StructRef
    | ArrayRef
    | RefNone => 1
  }
}

///|
pub fn entry_trampoline_type_codes(
  types : ArrayView[@types.ValueType],
) -> Array[Int32] {
  let codes : Array[Int32] = [
    for ty in types => entry_trampoline_value_type_code(ty)
  ]
  codes
}

///|
pub fn count_entry_trampoline_slots(
  types : ArrayView[@types.ValueType],
) -> Int32 {
  let mut slots = 0
  for ty in types {
    if ty is V128 {
      slots = slots + 2
    } else {
      slots = slots + 1
    }
  }
  slots
}

///|
pub fn entry_trampoline_signature_hash(
  param_types : ArrayView[@types.ValueType],
  result_types : ArrayView[@types.ValueType],
) -> Int64 {
  let mut hash = 0xcbf29ce484222325L
  let fnv_prime = 0x100000001b3L
  hash = hash ^ param_types.length().to_int64()
  hash = hash * fnv_prime
  for ty in param_types {
    hash = hash ^ entry_trampoline_value_type_code(ty).to_int64()
    hash = hash * fnv_prime
  }
  hash = hash ^ 0xffL
  hash = hash * fnv_prime
  hash = hash ^ result_types.length().to_int64()
  hash = hash * fnv_prime
  for ty in result_types {
    hash = hash ^ entry_trampoline_value_type_code(ty).to_int64()
    hash = hash * fnv_prime
  }
  hash
}

///|
priv struct SharedEntry {
  trampoline : InstalledTrampoline?
  size : Int32
  admissions : CodeAdmissions
}

///|
/// Host-only entry code receives both vmctx and the callee at invocation.
/// Share within one execution thread. Live bindings own their budget leases.
struct EntryTrampolineCache {
  entries : Map[Bytes, SharedEntry]
}

///|
pub fn EntryTrampolineCache::EntryTrampolineCache() -> EntryTrampolineCache {
  { entries: Map([]), }
}

///|
/// Drop cache ownership. Live contexts still pin their own entries.
pub fn EntryTrampolineCache::clear(self : EntryTrampolineCache) -> Unit {
  self.entries.clear()
}

///|
/// A signature is charged once per quota pool until its last binding retires.
/// The native mapping is finalized when its last managed reference goes away.
struct EntryTrampolineBindings {
  shared : EntryTrampolineCache
  bindings : Map[Bytes, (SharedEntry, @jit_ffi.CleanupOwner?)]
  quota : @jit_ffi.Quota?
}

///|
/// Bind once per context. Keep the bindings alive for all calls and suspended
/// continuations using their addresses.
///
/// ```moonbit check
/// test {
///   let cache = @wasmoon_jit.EntryTrampolineCache()
///   let a = cache.bind(None)
///   let b = cache.bind(None)
///   assert_eq(a.address([I32], [I32]), b.address([I32], [I32]))
/// }
/// ```
pub fn EntryTrampolineCache::bind(
  self : EntryTrampolineCache,
  quota : @jit_ffi.Quota?,
) -> EntryTrampolineBindings {
  { shared: self, bindings: Map([]), quota, }
}

///|
/// Release context reservations and pins after its last invocation retires.
pub fn EntryTrampolineBindings::clear(self : EntryTrampolineBindings) -> Unit {
  for _, binding in self.bindings {
    if binding.1 is Some(lease) {
      lease.close()
    }
  }
  self.bindings.clear()
}

///|
extern "c" fn integer_entry(params : Int32, results : Int32) -> Int64 = "wasmoon_integer_entry"

///|
/// Preserve the logical charge of the register-only bridge emitted by
/// build_entry_trampoline_for_target, even when it is linked statically.
fn integer_entry_charge(target : NativeTarget, slots : Int32) -> Int32 {
  match target {
    AArch64 => 72 + 4 * slots
    // The first R14 slot has no displacement. Later slots use disp8.
    X64 => if slots == 0 { 46 } else { 46 + 3 + 4 * (slots - 1) }
  }
}

///|
/// Compare the complete normalized signature, with a separator outside the
/// ABI type codes. Hash collisions must never select another calling sequence.
pub fn EntryTrampolineBindings::address(
  self : EntryTrampolineBindings,
  params : ArrayView[@types.ValueType],
  results : ArrayView[@types.ValueType],
) -> Int64 raise {
  let split = params.length()
  let direct = split <= 2 &&
    results.length() <= 1 &&
    params.all(t => entry_trampoline_value_type_code(t) <= 1) &&
    results.all(t => entry_trampoline_value_type_code(t) <= 1)
  if direct && self.quota is None {
    return integer_entry(split, results.length())
  }
  let key = Bytes::makei(split + 1 + results.length(), i => {
    if i < split {
      entry_trampoline_value_type_code(params[i]).to_byte()
    } else if i == split {
      b'\xff'
    } else {
      entry_trampoline_value_type_code(results[i - split - 1]).to_byte()
    }
  })
  fn address(entry : SharedEntry) -> Int64 {
    match entry.trampoline {
      Some(code) => code.entry_address()
      None => integer_entry(split, results.length())
    }
  }
  if self.bindings.get(key) is Some((entry, _)) {
    return address(entry)
  }
  let binding = match self.shared.entries.get(key) {
    Some(entry) => (entry, entry.admissions.acquire(self.quota, entry.size))
    None => {
      let target = host_native_target()
      let bytes = if direct {
        []
      } else {
        build_entry_trampoline_bytes(params, results, target)
      }
      let size = if direct {
        integer_entry_charge(target, split + results.length())
      } else {
        bytes.length()
      }
      let admissions = CodeAdmissions::{ charges: [], }
      let lease = admissions.acquire(self.quota, size)
      let trampoline = if direct {
        None
      } else {
        Some(JitCodeInstaller(fn(_) { None }).install_trampoline_bytes(bytes))
      }
      let entry = SharedEntry::{ trampoline, size, admissions, }
      self.shared.entries[key] = entry
      (entry, lease)
    }
  }
  self.bindings[key] = binding
  address(binding.0)
}
