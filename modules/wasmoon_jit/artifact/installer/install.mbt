///|
/// Structured failures from the Wasmoon-owned executable-code transaction.
#derive(Eq, Debug)
pub(all) suberror JitInstallError {
  ResolutionFailed(kind~ : String, name~ : String)
  AllocationFailed(function_index~ : Int32)
  RelocationFailed(function_index~ : Int32, message~ : String)
  ProtectionFailed(function_index~ : Int32)
  RegistrationFailed(function_index~ : Int32, message~ : String)
  PublicationFailed(message~ : String)
  TrampolineAllocationFailed(code_size~ : Int32)
  CodeQuotaExceeded
}

///|
/// A resolved import retained by a committed installation.
struct InstalledImport {
  identity : @artifact.ImportIdentity
  address : Int64
}

///|
pub fn InstalledImport::identity(
  self : InstalledImport,
) -> @artifact.ImportIdentity {
  self.identity
}

///|
pub fn InstalledImport::address(self : InstalledImport) -> Int64 {
  self.address
}

///|
/// Address-dependent metadata and entry identity for one committed function.
///
/// Returned metadata arrays are copies. The addresses remain valid only while
/// the owning `InstalledCode` is retained.
struct InstalledFunction {
  identity : @artifact.FunctionIdentity
  code_address : Int64
  entry_address : Int64
  code_size : Int32
  entry_offset : Int32
  frame_size : Int32
  sources : Array[@code_object.SourceSite]
  traps : Array[@code_object.TrapSite]
  safepoints : Array[@code_object.SafepointSite]
  unwind : Array[@code_object.UnwindDirective]
}

///|
pub fn InstalledFunction::identity(
  self : InstalledFunction,
) -> @artifact.FunctionIdentity {
  self.identity
}

///|
pub fn InstalledFunction::code_address(self : InstalledFunction) -> Int64 {
  self.code_address
}

///|
pub fn InstalledFunction::entry_address(self : InstalledFunction) -> Int64 {
  self.entry_address
}

///|
pub fn InstalledFunction::code_size(self : InstalledFunction) -> Int32 {
  self.code_size
}

///|
pub fn InstalledFunction::entry_offset(self : InstalledFunction) -> Int32 {
  self.entry_offset
}

///|
pub fn InstalledFunction::frame_size(self : InstalledFunction) -> Int32 {
  self.frame_size
}

///|
pub fn InstalledFunction::sources(
  self : InstalledFunction,
) -> Array[@code_object.SourceSite] {
  self.sources.copy()
}

///|
pub fn InstalledFunction::traps(
  self : InstalledFunction,
) -> Array[@code_object.TrapSite] {
  self.traps.copy()
}

///|
pub fn InstalledFunction::safepoints(
  self : InstalledFunction,
) -> Array[@code_object.SafepointSite] {
  self.safepoints.copy()
}

///|
pub fn InstalledFunction::unwind(
  self : InstalledFunction,
) -> Array[@code_object.UnwindDirective] {
  self.unwind.copy()
}

///|
/// Opaque ownership of a fully linked and executable artifact.
///
/// Construction is the publication boundary: no staged address is returned
/// before every mapping, relocation, metadata record, permission transition,
/// and instruction-cache flush has succeeded.
struct InstalledCode {
  executable_code : Array[ExecCode]
  imports : Array[InstalledImport]
  functions : Array[InstalledFunction]
}

///|
pub fn InstalledCode::imports(self : InstalledCode) -> Array[InstalledImport] {
  self.imports.copy()
}

///|
pub fn InstalledCode::functions(
  self : InstalledCode,
) -> Array[InstalledFunction] {
  // Keep executable handles reachable whenever address-bearing metadata escapes.
  self.executable_code.length() |> ignore
  self.functions.copy()
}

///|
pub fn InstalledCode::entry_address(
  self : InstalledCode,
  function_index : Int32,
) -> Int64? {
  for import_ in self.imports {
    if import_.identity.function_index == function_index {
      return Some(import_.address)
    }
  }
  for function in self.functions {
    if function.identity.function_index == function_index {
      return Some(function.entry_address)
    }
  }
  None
}

///|
/// Release every executable mapping owned by this installation.
///
/// The embedding must ensure that no invocation or continuation can still
/// enter these addresses. Repeated calls are harmless.
pub fn InstalledCode::release(self : InstalledCode) -> Unit {
  for code in self.executable_code {
    code.release() |> ignore
  }
  self.executable_code.clear()
}

///|
/// Opaque ownership of process-local executable trampoline code.
struct InstalledTrampoline {
  executable_code : ExecCode
}

///|
pub fn InstalledTrampoline::entry_address(self : InstalledTrampoline) -> Int64 {
  self.executable_code.ptr()
}

///|
/// Release this trampoline after its owning execution context is closed.
pub fn InstalledTrampoline::release(self : InstalledTrampoline) -> Unit {
  self.executable_code.release() |> ignore
}

///|
/// Installer policy plus the embedding-provided external/data symbol resolver.
struct JitCodeInstaller {
  resolver : (@code_object.RelocationTarget) -> Int64?
  current : Ref[InstalledCode?]
  code_quota : @jit_ffi.Quota?
}

///|
pub fn JitCodeInstaller::JitCodeInstaller(
  resolver : (@code_object.RelocationTarget) -> Int64?,
  code_quota~ : @jit_ffi.Quota? = None,
) -> JitCodeInstaller {
  { resolver, current: { val: None, }, code_quota, }
}

///|
/// Return the last fully committed installation, if any.
pub fn JitCodeInstaller::current(self : JitCodeInstaller) -> InstalledCode? {
  self.current.val
}

///|
/// Install process-local trampoline bytes without exposing allocation,
/// copying, permission changes, or instruction-cache mutation.
pub fn JitCodeInstaller::install_trampoline(
  self : JitCodeInstaller,
  code : Array[Int32],
) -> InstalledTrampoline raise JitInstallError {
  install_reserved_trampoline(
    code,
    reserve_code(self.code_quota, code.length()),
  )
}

///|
fn install_reserved_trampoline(
  code : Array[Int32],
  reservation : @jit_ffi.Reservation?,
) -> InstalledTrampoline raise JitInstallError {
  match ExecCode::try_alloc(code, reservation~) {
    Some(executable_code) => { executable_code, }
    None => raise TrampolineAllocationFailed(code_size=code.length())
  }
}

///|
/// A packed trampoline image and its single, growing code reservation.
struct TrampolineBatch {
  quota : @jit_ffi.Quota?
  mut reservation : @jit_ffi.Reservation?
  mut image : Array[Int32]
}

///|
pub fn TrampolineBatch::TrampolineBatch(
  quota : @jit_ffi.Quota?,
) -> TrampolineBatch {
  { quota, reservation: None, image: [], }
}

///|
/// Admit the bytes before retaining them and return the entry offset.
pub fn TrampolineBatch::append(
  self : TrampolineBatch,
  code : Array[Int32],
) -> Int32 raise JitInstallError {
  let offset = self.image.length()
  guard code.length() <= 0x7fff_ffff - offset else {
    raise TrampolineAllocationFailed(code_size=code.length())
  }
  let size = offset + code.length()
  if self.reservation is Some(reservation) {
    guard reservation.resize(size.to_int64()) else { raise CodeQuotaExceeded }
  } else if self.quota is Some(_) {
    self.reservation = reserve_code(self.quota, size)
  }
  self.image.append(code)
  offset
}

///|
/// Detach the reservation so later appends cannot resize a live mapping's charge.
pub fn TrampolineBatch::install(
  self : TrampolineBatch,
) -> InstalledTrampoline raise JitInstallError {
  let image = self.image
  let reservation = self.reservation
  self.image = []
  self.reservation = None
  install_reserved_trampoline(image, reservation)
}

///|
#derive(Eq)
priv enum InstallFailurePoint {
  Resolution
  Allocation
  Relocation
  Registration
  Protection
  Publication
}

///|
fn link_function(
  object : @code_object.UnlinkedCodeObject,
  function_index : Int32,
  code_address : Int64,
  resolver : (@code_object.RelocationTarget) -> Int64?,
) -> Array[Byte] raise JitInstallError {
  match object.architecture() {
    AArch64 =>
      @aarch64_target.prepare_aarch64_link(object).link(code_address, resolver) catch {
        error =>
          raise RelocationFailed(function_index~, message=error.to_string())
      }
    X64 =>
      @x64_target.prepare_x64_link(object).link(code_address, resolver) catch {
        error =>
          raise RelocationFailed(function_index~, message=error.to_string())
      }
  }
}

///|
/// Apply only the fields touched by the target linker. Offsets are relative
/// to the function in both the read-only image and the private view.
fn patch_mapped_function(
  function : @artifact.FunctionCode,
  address : Int64,
  veneers : Array[Int32],
  resolved : Map[@code_object.RelocationTarget, Int64],
  read : (Int32) -> UInt32,
  write : (Int32, Int64, Int32) -> Unit,
) -> Unit raise JitInstallError {
  let function_index = function.identity.function_index
  for i, r in function.relocations {
    guard resolved.get(r.target) is Some(symbol) else {
      raise RelocationFailed(
        function_index~,
        message="unresolved relocation \{i}",
      )
    }
    let target = symbol + r.addend
    let at = r.offset
    let ok = match r.kind {
      Absolute64 => {
        write(at, target, 8)
        true
      }
      X64PcRelative32 =>
        @x64_target.relocate_rel32(address, at, target, veneers[i], write)
      AArch64Call26 | AArch64Jump26 =>
        @aarch64_target.relocate_branch26(
          address,
          at,
          read(at),
          target,
          veneers[i],
          write,
        )
      AArch64Page21 =>
        match
          @aarch64_target.relocate_page21(
            read(at),
            address + at.to_int64(),
            target,
          ) {
          Some(word) => {
            write(at, word.to_int64(), 4)
            true
          }
          None => false
        }
      AArch64PageOffset12 => {
        write(
          at,
          @aarch64_target.relocate_page_offset12(read(at), target).to_int64(),
          4,
        )
        true
      }
    }
    if !ok {
      raise RelocationFailed(
        function_index~,
        message="relocation \{i} out of range",
      )
    }
  }
}

///|
fn target_kind_and_name(
  target : @code_object.RelocationTarget,
) -> (String, String) {
  match target {
    Code(symbol) => ("code", symbol.name)
    Data(symbol) => ("data", symbol.name)
    External(symbol) => ("external", symbol.name)
  }
}

///|
fn resolve_target_before_allocation(
  installer : JitCodeInstaller,
  resolved : Map[@code_object.RelocationTarget, Int64],
  target : @code_object.RelocationTarget,
) -> Int64 raise JitInstallError {
  if resolved.get(target) is Some(address) {
    return address
  }
  let address = match (installer.resolver)(target) {
    Some(address) if address != 0L => address
    _ => {
      let (kind, name) = target_kind_and_name(target)
      raise ResolutionFailed(kind~, name~)
    }
  }
  resolved[target] = address
  address
}

///|
fn resolve_static_targets(
  installer : JitCodeInstaller,
  loaded : LoadedArtifact,
) -> Map[@code_object.RelocationTarget, Int64] raise JitInstallError {
  let resolved : Map[@code_object.RelocationTarget, Int64] = Map([])
  let artifact = loaded.metadata
  for import_ in artifact.imports {
    let external_target = @code_object.RelocationTarget::External(
      import_.symbol,
    )
    let address = resolve_target_before_allocation(
      installer, resolved, external_target,
    )
    resolved[Code(CodeSymbol(import_.symbol.name))] = address
  }
  for function in artifact.functions {
    for relocation in function.relocations {
      match relocation.target {
        Code(_) => ()
        target =>
          resolve_target_before_allocation(installer, resolved, target)
          |> ignore
      }
    }
  }
  resolved
}

///|
fn release_staged_code(staged : Array[ExecCode]) -> Unit {
  for code in staged {
    code.release() |> ignore
  }
}

///|
fn first_function_index(artifact : @artifact.Artifact) -> Int32 {
  if artifact.functions.length() == 0 {
    -1
  } else {
    artifact.functions[0].identity.function_index
  }
}

///|
fn build_installed_imports(
  artifact : @artifact.Artifact,
  resolved : Map[@code_object.RelocationTarget, Int64],
) -> Array[InstalledImport] raise JitInstallError {
  let imports : Array[InstalledImport] = []
  for import_ in artifact.imports {
    let target = @code_object.RelocationTarget::External(import_.symbol)
    let address = match resolved.get(target) {
      Some(address) => address
      None => raise ResolutionFailed(kind="external", name=import_.symbol.name)
    }
    imports.push({ identity: import_, address, })
  }
  imports
}

///|
fn build_installed_function(
  source : @artifact.FunctionCode,
  code_address : Int64,
  code_size : Int32,
) -> InstalledFunction raise JitInstallError {
  if source.entry_offset < 0 || source.entry_offset >= code_size {
    raise RegistrationFailed(
      function_index=source.identity.function_index,
      message="entry offset is outside linked code",
    )
  }
  {
    identity: source.identity,
    code_address,
    entry_address: code_address + source.entry_offset.to_int64(),
    code_size,
    entry_offset: source.entry_offset,
    frame_size: source.frame_size,
    sources: source.sources.copy(),
    traps: source.traps.copy(),
    safepoints: source.safepoints.copy(),
    unwind: source.unwind.copy(),
  }
}

///|
fn install_artifact_with_failure(
  installer : JitCodeInstaller,
  loaded : LoadedArtifact,
  failure? : InstallFailurePoint,
) -> InstalledCode raise JitInstallError {
  let artifact = loaded.metadata
  let function_index = first_function_index(artifact)
  if failure == Some(Resolution) {
    raise ResolutionFailed(kind="injected", name="resolution")
  }
  let resolved = resolve_static_targets(installer, loaded)
  let { offsets, size, code_bytes, lengths, veneer_offsets, .. } = loaded.layout
  let staged : Array[ExecCode] = []
  errdefer release_staged_code(staged)
  if size > 0 {
    let reservation = reserve_code(installer.code_quota, code_bytes)
    let code = match
      ExecCode::try_stage(size, file=loaded.file, code_bytes~, reservation~) {
      Some(code) => code
      None => raise AllocationFailed(function_index~)
    }
    staged.push(code)
    if failure == Some(Allocation) {
      raise AllocationFailed(function_index~)
    }
  }
  let base = if staged.is_empty() { 0L } else { staged[0].ptr() }
  if artifact.functions.any(f => f.relocations.any(r => r.target is Code(_))) {
    for index, source in artifact.functions {
      let address = base +
        offsets[index].to_int64() +
        source.entry_offset.to_int64()
      resolved[Code(source.identity.symbol)] = address
    }
  }
  if failure == Some(Relocation) {
    raise RelocationFailed(function_index~, message="injected failure")
  }
  // Only live code needs a staging buffer.
  let image = if loaded.file is None {
    Some(FixedArray::make(size, b'\x00'))
  } else {
    None
  }
  for index, function in artifact.functions {
    let offset = offsets[index]
    let function_index = function.identity.function_index
    if loaded.file is Some(file) {
      if function.relocations.is_empty() {
        continue
      }
      let start = file.size().to_int() - size + offset
      let mut ok = true
      patch_mapped_function(
        function,
        base + offset.to_int64(),
        veneer_offsets[index],
        resolved,
        at => file.word(start + at),
        (at, value, width) => {
          if !staged[0].0.patch_mapped(offset + at, value, width) {
            ok = false
          }
        },
      )
      if !ok {
        raise RelocationFailed(
          function_index~,
          message="mapped code patch failed",
        )
      }
      continue
    }
    let object = loaded.code_objects[index]
    let bytes = if function.relocations.is_empty() {
      object.code()
    } else {
      link_function(object, function_index, base + offset.to_int64(), target => {
        resolved.get(target)
      })
    }
    if bytes.length() != lengths[index] {
      raise RelocationFailed(
        function_index~,
        message="link plan does not match image layout",
      )
    }
    image.unwrap().mut_view(start=offset).blit_from_array(bytes[:])
  }
  if failure == Some(Registration) {
    raise RegistrationFailed(function_index~, message="injected failure")
  }
  let functions : Array[InstalledFunction] = []
  for index, source in artifact.functions {
    functions.push(
      build_installed_function(
        source,
        base + offsets[index].to_int64(),
        lengths[index],
      ),
    )
  }
  let imports = build_installed_imports(artifact, resolved)
  if failure == Some(Protection) {
    raise ProtectionFailed(function_index~)
  }
  if size > 0 {
    if !staged[0].finalize(image) {
      raise ProtectionFailed(function_index~)
    }
  }
  let installed = { executable_code: staged, imports, functions, }
  if failure == Some(Publication) {
    raise PublicationFailed(message="injected failure")
  }
  installer.current.val = Some(installed)
  installed
}

///|
/// Install one verified live or decoded artifact as a single transaction.
pub fn JitCodeInstaller::install(
  self : JitCodeInstaller,
  loaded : LoadedArtifact,
) -> InstalledCode raise JitInstallError {
  install_artifact_with_failure(self, loaded)
}

///|
/// Reserve a logical code charge for a mapping or an entry binding.
pub fn reserve_code(
  code_quota : @jit_ffi.Quota?,
  size : Int32,
) -> @jit_ffi.Reservation? raise JitInstallError {
  match code_quota {
    Some(quota) => {
      let reservation = @jit_ffi.Reservation::new(quota, size.to_int64())
      guard reservation.valid() else { raise CodeQuotaExceeded }
      Some(reservation)
    }
    None => None
  }
}
