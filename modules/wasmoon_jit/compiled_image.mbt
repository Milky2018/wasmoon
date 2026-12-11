///|
/// A Store's admission to one immutable native image. All instance-specific
/// import bindings are reached through the caller's function table.
struct CompiledImageLease {
  mut image : InstalledCode?
  reservation : @jit_ffi.Reservation?
}

///|
pub fn LoadedArtifact::acquire_image(
  self : LoadedArtifact,
  code_quota~ : @jit_ffi.Quota? = None,
) -> CompiledImageLease raise JitInstallError {
  let reservation = code_quota.map(quota => @jit_ffi.Reservation::new(quota, 0L))
  fn admit(bytes : Int32) -> Unit raise JitInstallError {
    if reservation is Some(lease) &&
      (!lease.valid() || !lease.resize(bytes.to_int64())) {
      raise CodeQuotaExceeded
    }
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
/// Entry code belongs to the prepared artifact. Each instance pays its quota
/// once per used signature and may release its admission independently.
struct InstanceEntries {
  shared : Map[(Bytes, Bytes), (InstalledTrampoline, Int32)]
  admitted : Map[(Bytes, Bytes), (Int64, @jit_ffi.Reservation?)]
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
  fn reserve(size : Int32) -> @jit_ffi.Reservation? raise JitInstallError {
    let reservation = self.quota.map(quota => {
      @jit_ffi.Reservation::new(quota, size.to_int64())
    })
    if reservation is Some(lease) && !lease.valid() {
      raise CodeQuotaExceeded
    }
    reservation
  }
  let (entry, reservation) = match self.shared.get(key) {
    Some((entry, size)) => (entry, reserve(size))
    None => {
      let target = host_native_target() catch {
        err => raise PublicationFailed(message=err.to_string())
      }
      let bytes = build_entry_trampoline_bytes(params, results, target) catch {
        err => raise PublicationFailed(message=err.to_string())
      }
      let size = bytes.length()
      let admission = reserve(size)
      let entry = JitCodeInstaller(fn(_) { None }).install_trampoline_bytes(
        bytes,
      )
      self.shared[key] = (entry, size)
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
