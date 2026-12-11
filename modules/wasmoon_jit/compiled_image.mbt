///|
priv struct CodeCharge {
  reservation : @jit_ffi.Reservation
  mut users : Int32
}

///|
priv struct CodeAdmissions {
  charges : Array[CodeCharge]
}

///|
/// Share one reservation among live users of this code in the same quota pool.
fn CodeAdmissions::acquire(
  self : CodeAdmissions,
  quota : @jit_ffi.Quota?,
  bytes : Int32,
) -> @jit_ffi.CleanupOwner? raise JitInstallError {
  guard quota is Some(quota) else { return None }
  let charge = match
    self.charges.iter().find_first(c => c.reservation.matches(quota)) {
    Some(charge) => charge
    None => {
      let reservation = @jit_ffi.Reservation::new(quota, bytes.to_int64())
      guard reservation.valid() else { raise CodeQuotaExceeded }
      let charge = { reservation, users: 0, }
      self.charges.push(charge)
      charge
    }
  }
  charge.users += 1
  Some(
    CleanupOwner(fn() {
      charge.users -= 1
      if charge.users == 0 {
        charge.reservation.close()
        for i, entry in self.charges {
          if physical_equal(entry, charge) {
            self.charges.remove(i) |> ignore
            break
          }
        }
      }
    }),
  )
}

///|
priv struct SharedEntry {
  trampoline : InstalledTrampoline
  size : Int32
  admissions : CodeAdmissions
}

///|
/// A Store's admission to one immutable native image. All instance-specific
/// import bindings are reached through the caller's function table.
struct CompiledImageLease {
  mut image : InstalledCode?
  reservation : @jit_ffi.CleanupOwner?
}

///|
pub fn LoadedArtifact::acquire_image(
  self : LoadedArtifact,
  code_quota~ : @jit_ffi.Quota? = None,
) -> CompiledImageLease raise JitInstallError {
  let mut reservation = None
  fn admit(bytes : Int32) -> Unit raise JitInstallError {
    reservation = self.admissions.acquire(code_quota, bytes)
  }
  if self.image is None {
    let artifact = self.verified.artifact
    let layout = shaped_vmcontext_layout(artifact.manifest.context_shape)
    let dispatch : Map[String, Array[Byte]] = Map([])
    for import_ in artifact.imports {
      dispatch[import_.symbol.name] = import_dispatch_code(
        artifact.manifest.target.architecture,
        layout.func_table_offset,
        import_.function_index,
      )
    }
    let symbols = RuntimeSymbolResolver::with_wasmoon_runtime_symbols()
    let installer = JitCodeInstaller(fn(target) {
      match target {
        External(symbol) => symbols.resolve(symbol.name)
        _ => None
      }
    })
    let mut image_bytes = 0
    let image = installer.install(self.verified, dispatch~, admit=bytes => {
      admit(bytes)
      image_bytes = bytes
    })
    self.image_bytes = image_bytes
    self.image = Some(image)
  } else {
    admit(self.image_bytes)
  }
  { image: self.image, reservation, }
}

///|
pub fn CompiledImageLease::functions(
  self : CompiledImageLease,
) -> Array[InstalledFunction] {
  guard self.image is Some(image) else { return [] }
  image.functions()
}

///|
pub fn CompiledImageLease::release(self : CompiledImageLease) -> Unit {
  self.image = None
  if self.reservation is Some(lease) {
    lease.close()
  }
}

///|
/// Entry code belongs to the prepared artifact. Instances sharing a quota pool
/// share admission for each signature and release their leases independently.
struct InstanceEntries {
  shared : Map[(Bytes, Bytes), SharedEntry]
  admitted : Map[(Bytes, Bytes), (Int64, @jit_ffi.CleanupOwner?)]
  quota : @jit_ffi.Quota?
}

///|
pub fn LoadedArtifact::open_entries(
  self : LoadedArtifact,
  quota : @jit_ffi.Quota?,
) -> InstanceEntries {
  { shared: self.entries, admitted: Map([]), quota, }
}

///|
pub fn InstanceEntries::entry(
  self : InstanceEntries,
  params : ArrayView[@types.ValueType],
  results : ArrayView[@types.ValueType],
) -> Int64 raise JitInstallError {
  fn codes(types : ArrayView[@types.ValueType]) -> Bytes {
    Bytes::makei(types.length(), i => {
      entry_trampoline_value_type_code(types[i]).to_byte()
    })
  }
  let key = (codes(params), codes(results))
  if self.admitted.get(key) is Some((pointer, _)) {
    return pointer
  }
  let (entry, reservation) = match self.shared.get(key) {
    Some(shared) =>
      (shared.trampoline, shared.admissions.acquire(self.quota, shared.size))
    None => {
      let target = host_native_target() catch {
        err => raise PublicationFailed(message=err.to_string())
      }
      let bytes = build_entry_trampoline_bytes(params, results, target) catch {
        err => raise PublicationFailed(message=err.to_string())
      }
      let size = bytes.length()
      let admissions = CodeAdmissions::{ charges: [], }
      let admission = admissions.acquire(self.quota, size)
      let entry = JitCodeInstaller(fn(_) { None }).install_trampoline_bytes(
        bytes,
      )
      self.shared[key] = { trampoline: entry, size, admissions, }
      (entry, admission)
    }
  }
  let pointer = entry.entry_address()
  self.admitted[key] = (pointer, reservation)
  pointer
}

///|
pub fn InstanceEntries::clear(self : InstanceEntries) -> Unit {
  for _, pair in self.admitted {
    if pair.1 is Some(lease) {
      lease.close()
    }
  }
  self.admitted.clear()
}
