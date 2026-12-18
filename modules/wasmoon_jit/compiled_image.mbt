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
    let artifact = self.verified.metadata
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
pub fn CompiledImageLease::functions_view(
  self : CompiledImageLease,
) -> ArrayView[InstalledFunction] {
  guard self.image is Some(image) else { return [][:] }
  image.functions_view()
}

///|
pub fn CompiledImageLease::function_by_wasm_index(
  self : CompiledImageLease,
  function_index : Int32,
) -> InstalledFunction? {
  guard self.image is Some(image) else { return None }
  image.function_by_wasm_index(function_index)
}

///|
pub fn CompiledImageLease::release(self : CompiledImageLease) -> Unit {
  self.image = None
  if self.reservation is Some(lease) {
    lease.close()
  }
}
