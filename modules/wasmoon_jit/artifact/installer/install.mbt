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
  let signature = self.identity.signature
  {
    ..self.identity,
    signature: Signature(signature.params, signature.results),
  }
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
  let signature = self.identity.signature
  {
    ..self.identity,
    signature: Signature(signature.params, signature.results),
  }
}

///|
pub fn InstalledFunction::function_index(self : InstalledFunction) -> Int32 {
  self.identity.function_index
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
  code_size : Int32
  executable_code : ExecCode
}

///|
pub fn InstalledTrampoline::entry_address(self : InstalledTrampoline) -> Int64 {
  self.executable_code.ptr()
}

///|
pub fn InstalledTrampoline::code_size(self : InstalledTrampoline) -> Int32 {
  self.code_size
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
  self.install_trampoline_bytes(code.map(Int32::to_byte))
}

///|
pub fn JitCodeInstaller::install_trampoline_bytes(
  self : JitCodeInstaller,
  code : Array[Byte],
) -> InstalledTrampoline raise JitInstallError {
  let reservation = self.reserve_code(code.length())
  match ExecCode::try_alloc(code, reservation~) {
    Some(executable_code) => { executable_code, code_size: code.length(), }
    None => raise TrampolineAllocationFailed(code_size=code.length())
  }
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
priv enum PreparedLink {
  PreparedAArch64(
    @aarch64_target.AArch64LinkPlan[@code_object.RelocationTarget],
  )
  PreparedX64(@x64_target.X64LinkPlan[@code_object.RelocationTarget])
}

///|
fn PreparedLink::code(self : PreparedLink) -> Array[Byte] {
  match self {
    PreparedAArch64(plan) => plan.code()
    PreparedX64(plan) => plan.code()
  }
}

///|
fn PreparedLink::link(
  self : PreparedLink,
  code_address : Int64,
  resolver : (@code_object.RelocationTarget) -> Int64?,
) -> Array[Byte] raise JitInstallError {
  match self {
    PreparedAArch64(plan) =>
      plan.link(code_address, resolver) catch {
        error =>
          raise RelocationFailed(function_index=-1, message=error.to_string())
      }
    PreparedX64(plan) =>
      plan.link(code_address, resolver) catch {
        error =>
          raise RelocationFailed(function_index=-1, message=error.to_string())
      }
  }
}

///|
fn prepare_links(
  loaded : LoadedArtifact,
) -> Array[PreparedLink] raise JitInstallError {
  let architecture = loaded.artifact.manifest.target.architecture
  let plans : Array[PreparedLink] = []
  let functions = loaded.artifact.functions
  for index, object in loaded.code_objects() {
    let function_index = functions[index].identity.function_index
    match architecture {
      AArch64 => {
        let plan = @aarch64_target.prepare_aarch64_link(object) catch {
          error =>
            raise RelocationFailed(function_index~, message=error.to_string())
        }
        plans.push(PreparedAArch64(plan))
      }
      X64 => {
        let plan = @x64_target.prepare_x64_link(object) catch {
          error =>
            raise RelocationFailed(function_index~, message=error.to_string())
        }
        plans.push(PreparedX64(plan))
      }
    }
  }
  plans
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
  dispatch : Map[String, Array[Byte]],
) -> Map[@code_object.RelocationTarget, Int64] raise JitInstallError {
  let resolved : Map[@code_object.RelocationTarget, Int64] = Map([])
  let artifact = loaded.artifact
  for import_ in artifact.imports {
    if dispatch.contains(import_.symbol.name) {
      continue
    }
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
        External(symbol) if dispatch.contains(symbol.name) => ()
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
  linked_code : Array[Byte],
) -> InstalledFunction raise JitInstallError {
  if source.entry_offset < 0 || source.entry_offset >= linked_code.length() {
    raise RegistrationFailed(
      function_index=source.identity.function_index,
      message="entry offset is outside linked code",
    )
  }
  {
    identity: source.identity,
    code_address,
    entry_address: code_address + source.entry_offset.to_int64(),
    code_size: linked_code.length(),
    entry_offset: source.entry_offset,
    frame_size: source.frame_size,
    sources: source.sources.copy(),
    traps: source.traps.copy(),
    safepoints: source.safepoints.copy(),
    unwind: source.unwind.copy(),
  }
}

///|
fn aligned_code_offset(
  size : Int32,
  length : Int32,
  alignment : Int32,
) -> Int32? {
  let start = (size.to_int64() + alignment.to_int64() - 1L) &
    -alignment.to_int64()
  if start + length.to_int64() > 2147483647L {
    None
  } else {
    Some(start.to_int())
  }
}

///|
/// Append a native callable entry and return its aligned byte offset.
pub fn append_trampoline_bytes(
  image : Array[Byte],
  code : Array[Byte],
) -> Int32 raise JitInstallError {
  guard aligned_code_offset(image.length(), code.length(), 16) is Some(start) else {
    raise TrampolineAllocationFailed(code_size=code.length())
  }
  while image.length() < start {
    image.push(b'\x00')
  }
  image.append(code)
  start
}

///|
fn install_artifact_with_failure(
  installer : JitCodeInstaller,
  loaded : LoadedArtifact,
  failure? : InstallFailurePoint,
  dispatch~ : Map[String, Array[Byte]] = Map([]),
  admit~ : (Int32) -> Unit raise JitInstallError = fn(_) { () },
) -> InstalledCode raise JitInstallError {
  let artifact = loaded.artifact
  let function_index = first_function_index(artifact)
  if failure == Some(Resolution) {
    raise ResolutionFailed(kind="injected", name="resolution")
  }
  let resolved = resolve_static_targets(installer, loaded, dispatch)
  let plans = prepare_links(loaded)
  let staged : Array[ExecCode] = []
  errdefer release_staged_code(staged)
  // Lay out the artifact before allocating any executable address. Padding is
  // physical storage; code quota continues to charge the linked code bytes.
  let offsets : Array[Int32] = []
  let mut size = 0
  let mut code_bytes = 0
  for plan in plans {
    let length = plan.code().length()
    guard aligned_code_offset(size, length, 64) is Some(start) else {
      raise AllocationFailed(function_index~)
    }
    size = start
    offsets.push(size)
    size += length
    code_bytes += length
  }
  let dispatch_offsets : Map[String, Int32] = Map([])
  for name, bytes in dispatch {
    guard aligned_code_offset(size, bytes.length(), 4) is Some(start) else {
      raise AllocationFailed(function_index~)
    }
    size = start
    dispatch_offsets[name] = size
    size += bytes.length()
    code_bytes += bytes.length()
  }
  admit(code_bytes)
  if size > 0 {
    let reservation = installer.reserve_code(code_bytes)
    let code = match ExecCode::try_stage(size, code_bytes~, reservation~) {
      Some(code) => code
      None => raise AllocationFailed(function_index~)
    }
    staged.push(code)
    if failure == Some(Allocation) {
      raise AllocationFailed(function_index~)
    }
  }
  let base = if staged.is_empty() { 0L } else { staged[0].ptr() }
  for import_ in artifact.imports {
    if dispatch_offsets.get(import_.symbol.name) is Some(offset) {
      let address = base + offset.to_int64()
      resolved[External(import_.symbol)] = address
      resolved[Code(CodeSymbol(import_.symbol.name))] = address
    }
  }
  for index, source in artifact.functions {
    let address = base +
      offsets[index].to_int64() +
      source.entry_offset.to_int64()
    resolved[Code(source.identity.symbol)] = address
  }
  if failure == Some(Relocation) {
    raise RelocationFailed(function_index~, message="injected failure")
  }
  let linked_code : Array[Array[Byte]] = []
  for index, plan in plans {
    let current_index = artifact.functions[index].identity.function_index
    let bytes = plan.link(base + offsets[index].to_int64(), target => {
      resolved.get(target)
    }) catch {
      RelocationFailed(function_index=_, message~) =>
        raise RelocationFailed(function_index=current_index, message~)
      error => raise error
    }
    linked_code.push(bytes)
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
        linked_code[index],
      ),
    )
  }
  let imports = build_installed_imports(artifact, resolved)
  if failure == Some(Protection) {
    raise ProtectionFailed(function_index~)
  }
  if size > 0 {
    let image = FixedArray::make(size, b'\x00')
    for index, bytes in linked_code {
      for at, byte in bytes {
        image[offsets[index] + at] = byte
      }
    }
    for name, bytes in dispatch {
      let offset = dispatch_offsets[name]
      for i, byte in bytes {
        image[offset + i] = byte
      }
    }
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
  dispatch~ : Map[String, Array[Byte]] = Map([]),
  admit~ : (Int32) -> Unit raise JitInstallError = fn(_) { () },
) -> InstalledCode raise JitInstallError {
  install_artifact_with_failure(self, loaded, dispatch~, admit~)
}

///|
fn JitCodeInstaller::reserve_code(
  self : JitCodeInstaller,
  size : Int32,
) -> @jit_ffi.Reservation? raise JitInstallError {
  match self.code_quota {
    Some(quota) => {
      let reservation = @jit_ffi.Reservation::new(quota, size.to_int64())
      guard reservation.valid() else { raise CodeQuotaExceeded }
      Some(reservation)
    }
    None => None
  }
}
