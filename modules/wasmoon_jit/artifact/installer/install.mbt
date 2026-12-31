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
  mut sources : Array[@code_object.SourceSite]
  mut lazy_sources : (() -> Array[@code_object.SourceSite])?
  mut lazy_diagnostics : (() -> (
    Array[@code_object.SourceSite],
    Array[@code_object.TrapSite],
    Array[@code_object.SafepointSite],
    Array[@code_object.UnwindDirective],
  ))?
  mut traps : Array[@code_object.TrapSite]
  mut safepoints : Array[@code_object.SafepointSite]
  mut unwind : Array[@code_object.UnwindDirective]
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
fn InstalledFunction::ensure_sources(
  self : InstalledFunction,
) -> Array[@code_object.SourceSite] {
  if self.lazy_sources is Some(load) {
    self.sources = load()
    self.lazy_sources = None
  }
  self.sources
}

///|
pub fn InstalledFunction::sources(
  self : InstalledFunction,
) -> Array[@code_object.SourceSite] {
  self.ensure_sources().copy()
}

///|
/// Return non-empty source sites with byte offsets or inline origins without
/// copying unaffected functions across an image.
pub fn InstalledFunction::filtered_sources(
  self : InstalledFunction,
) -> Array[@code_object.SourceSite] {
  let raw_sources = self.ensure_sources()
  let filtered : Array[@code_object.SourceSite] = []
  for site in raw_sources {
    if site.length > 0 &&
      (
        site.source.byte_offset is Some(_) ||
        site.source.inline_origin is Some(_)
      ) {
      filtered.push(site)
    }
  }
  filtered
}

///|
fn InstalledFunction::ensure_diagnostics(self : InstalledFunction) -> Unit {
  if self.lazy_diagnostics is Some(load) {
    let (sources, traps, safepoints, unwind) = load()
    self.sources = sources
    self.lazy_sources = None
    self.traps = traps
    self.safepoints = safepoints
    self.unwind = unwind
    self.lazy_diagnostics = None
  }
}

///|
pub fn InstalledFunction::traps(
  self : InstalledFunction,
) -> Array[@code_object.TrapSite] {
  self.ensure_diagnostics()
  self.traps.copy()
}

///|
pub fn InstalledFunction::safepoints(
  self : InstalledFunction,
) -> Array[@code_object.SafepointSite] {
  self.ensure_diagnostics()
  self.safepoints.copy()
}

///|
pub fn InstalledFunction::unwind(
  self : InstalledFunction,
) -> Array[@code_object.UnwindDirective] {
  self.ensure_diagnostics()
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
  by_func_index : FixedArray[Int32]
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
pub fn InstalledCode::functions_view(
  self : InstalledCode,
) -> ArrayView[InstalledFunction] {
  self.executable_code.length() |> ignore
  self.functions[:]
}

///|
pub fn InstalledCode::function_by_wasm_index(
  self : InstalledCode,
  function_index : Int32,
) -> InstalledFunction? {
  self.executable_code.length() |> ignore
  guard function_index >= 0 && function_index < self.by_func_index.length() else {
    return None
  }
  let slot = self.by_func_index[function_index]
  if slot >= 0 && slot < self.functions.length() {
    Some(self.functions[slot])
  } else {
    None
  }
}

///|
pub fn InstalledCode::entry_address(
  self : InstalledCode,
  function_index : Int32,
) -> Int64? {
  if self.function_by_wasm_index(function_index) is Some(function) {
    return Some(function.entry_address)
  }
  for import_ in self.imports {
    if import_.identity.function_index == function_index {
      return Some(import_.address)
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
pub fn JitCodeInstaller::install_trampoline_bytes(
  self : JitCodeInstaller,
  code : Array[Byte],
) -> InstalledTrampoline raise JitInstallError {
  install_reserved_trampoline(
    code,
    reserve_code(self.code_quota, code.length()),
  )
}

///|
fn install_reserved_trampoline(
  code : Array[Byte],
  reservation : @jit_ffi.Reservation?,
) -> InstalledTrampoline raise JitInstallError {
  match ExecCode::try_alloc(code, reservation~) {
    Some(executable_code) => { executable_code, code_size: code.length(), }
    None => raise TrampolineAllocationFailed(code_size=code.length())
  }
}

///|
/// A packed trampoline image and its single, growing code reservation.
struct TrampolineBatch {
  quota : @jit_ffi.Quota?
  mut reservation : @jit_ffi.Reservation?
  mut image : Array[Byte]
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
  self.append_bytes(code.map(Int32::to_byte))
}

///|
pub fn TrampolineBatch::append_bytes(
  self : TrampolineBatch,
  code : Array[Byte],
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
/// Only a verified code object can provide the bytes and relocation records.
/// Keep its veneer slots private until the arena assigns an address.
pub struct BodyLinkPlan {
  size : Int32
  priv object : @code_object.UnlinkedCodeObject
  priv relocations : Array[@code_object.Relocation]
  priv veneers : Array[Int32]
}

///|
pub fn prepare_body_link(
  object : @code_object.UnlinkedCodeObject,
  function_index : Int32,
) -> BodyLinkPlan raise JitInstallError {
  let relocations = object.relocations()
  guard @artifact.body_layout(object.code_size(), relocations)
    is Some((size, veneers)) else {
    raise RelocationFailed(function_index~, message="code image too large")
  }
  { size, object, relocations, veneers, }
}

///|
pub fn BodyLinkPlan::link(
  self : BodyLinkPlan,
  function_index : Int32,
  address : Int64,
  resolver : (@code_object.RelocationTarget) -> Int64?,
) -> Array[Byte] raise JitInstallError {
  if address < 0L ||
    (self.object.architecture() == AArch64 && address % 4L != 0L) {
    raise RelocationFailed(function_index~, message="invalid code base")
  }
  let code = self.object.code()
  if self.relocations.is_empty() {
    return code
  }
  for _ in code.length()..<self.size {
    code.push(b'\x00')
  }
  patch_relocations(
    function_index,
    self.relocations,
    address,
    self.veneers,
    resolver,
    at => {
      code[at].to_uint() |
      (code[at + 1].to_uint() << 8) |
      (code[at + 2].to_uint() << 16) |
      (code[at + 3].to_uint() << 24)
    },
    (at, value, width) => {
      for i in 0..<width {
        code[at + i] = (value >> (8 * i)).to_byte()
      }
    },
  )
  code
}

///|
fn lookup_relocation_address(
  target : @code_object.RelocationTarget,
  default_code_addresses : FixedArray[Int64],
  resolved : Map[@code_object.RelocationTarget, Int64],
) -> Int64? {
  if target is Code(symbol) &&
    @artifact.parse_default_wasm_func_symbol(symbol.name) is Some(func_idx) &&
    func_idx >= 0 &&
    func_idx < default_code_addresses.length() {
    let addr = default_code_addresses[func_idx]
    if addr != 0L {
      return Some(addr)
    }
  }
  resolved.get(target)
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
  default_code_addresses~ : FixedArray[Int64] = [],
) -> Unit raise JitInstallError {
  patch_relocations(
    function.identity.function_index,
    function.relocations,
    address,
    veneers,
    target => {
      lookup_relocation_address(target, default_code_addresses, resolved)
    },
    read,
    write,
  )
}

///|
fn patch_relocations(
  function_index : Int32,
  relocations : Array[@code_object.Relocation],
  address : Int64,
  veneers : Array[Int32],
  resolve : (@code_object.RelocationTarget) -> Int64?,
  read : (Int32) -> UInt32,
  write : (Int32, Int64, Int32) -> Unit,
) -> Unit raise JitInstallError {
  for i, r in relocations {
    guard resolve(r.target) is Some(symbol) else {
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
  dispatch : Map[String, Array[Byte]],
) -> Map[@code_object.RelocationTarget, Int64] raise JitInstallError {
  let resolved : Map[@code_object.RelocationTarget, Int64] = Map([])
  let artifact = loaded.metadata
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
  code_size : Int32,
  lazy_sources~ : (() -> Array[@code_object.SourceSite])? = None,
  lazy_diagnostics~ : (() -> (
    Array[@code_object.SourceSite],
    Array[@code_object.TrapSite],
    Array[@code_object.SafepointSite],
    Array[@code_object.UnwindDirective],
  ))? = None,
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
    sources: source.sources,
    lazy_sources,
    lazy_diagnostics,
    traps: source.traps,
    safepoints: source.safepoints,
    unwind: source.unwind,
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
  offset_hint~ : UInt32 = 0U,
  admit~ : (Int32) -> Unit raise JitInstallError = fn(_) { () },
) -> InstalledCode raise JitInstallError {
  let artifact = loaded.metadata
  let function_index = first_function_index(artifact)
  if failure == Some(Resolution) {
    raise ResolutionFailed(kind="injected", name="resolution")
  }
  let resolved = resolve_static_targets(installer, loaded, dispatch)
  let { offsets, lengths, veneer_offsets, .. } = loaded.layout
  let staged : Array[ExecCode] = []
  errdefer release_staged_code(staged)
  // A mapped v16 image has a fixed length. Keep its generated dispatch
  // entries in a second allocation owned by the same installation.
  let mapped = loaded.file is Some(_)
  let buffer_start = if mapped { loaded.layout.size } else { 0 }
  let mut size = loaded.layout.size
  let mut code_bytes = loaded.layout.code_bytes
  let dispatch_offsets : Map[String, Int32] = Map([])
  for name, bytes in dispatch {
    guard aligned_code_offset(size, bytes.length(), 4) is Some(start) else {
      raise AllocationFailed(function_index~)
    }
    size = start
    dispatch_offsets[name] = size - buffer_start
    size += bytes.length()
    code_bytes += bytes.length()
  }
  admit(code_bytes)
  let body_size = if mapped { loaded.layout.size } else { size }
  let body_charge = if mapped { loaded.layout.code_bytes } else { code_bytes }
  if body_size > 0 {
    let reservation = reserve_code(installer.code_quota, body_charge)
    let code = match
      ExecCode::try_stage(
        body_size,
        file=loaded.file,
        code_bytes=body_charge,
        offset_hint=if body_size <= 512 { offset_hint } else { 0U },
        reservation~,
      ) {
      Some(code) => code
      None => raise AllocationFailed(function_index~)
    }
    staged.push(code)
    if failure == Some(Allocation) {
      raise AllocationFailed(function_index~)
    }
  }
  let base = if staged.is_empty() { 0L } else { staged[0].ptr() }
  let image = FixedArray::make(size - buffer_start, b'\x00')
  for name, bytes in dispatch {
    image.mut_view(start=dispatch_offsets[name]).blit_from_array(bytes[:])
  }
  let dispatch_base = if mapped && !image.is_empty() {
    let charge = code_bytes - body_charge
    let reservation = reserve_code(installer.code_quota, charge)
    guard ExecCode::try_stage(image.length(), code_bytes=charge, reservation~)
      is Some(code) else {
      raise AllocationFailed(function_index~)
    }
    staged.push(code)
    if !code.finalize(Some(image)) {
      raise ProtectionFailed(function_index~)
    }
    code.ptr()
  } else {
    base
  }
  let mut max_default_code_idx = -1
  for import_ in artifact.imports {
    if @artifact.parse_default_wasm_func_symbol(import_.symbol.name)
      is Some(idx) &&
      idx > max_default_code_idx {
      max_default_code_idx = idx
    }
  }
  for source in artifact.functions {
    if @artifact.parse_default_wasm_func_symbol(source.identity.symbol.name)
      is Some(idx) &&
      idx > max_default_code_idx {
      max_default_code_idx = idx
    }
  }
  let default_code_addresses : FixedArray[Int64] = if max_default_code_idx >= 0 {
    FixedArray::make(max_default_code_idx + 1, 0L)
  } else {
    []
  }
  for import_ in artifact.imports {
    let target_address = if dispatch_offsets.get(import_.symbol.name)
      is Some(offset) {
      let address = dispatch_base + offset.to_int64()
      resolved[External(import_.symbol)] = address
      Some(address)
    } else {
      resolved.get(External(import_.symbol))
    }
    if target_address is Some(address) {
      match @artifact.parse_default_wasm_func_symbol(import_.symbol.name) {
        Some(idx) if idx <= max_default_code_idx =>
          default_code_addresses[idx] = address
        _ => resolved[Code(CodeSymbol(import_.symbol.name))] = address
      }
    }
  }
  for index, source in artifact.functions {
    let address = base +
      offsets[index].to_int64() +
      source.entry_offset.to_int64()
    match
      @artifact.parse_default_wasm_func_symbol(source.identity.symbol.name) {
      Some(idx) if idx <= max_default_code_idx =>
        default_code_addresses[idx] = address
      _ => resolved[Code(source.identity.symbol)] = address
    }
  }
  if failure == Some(Relocation) {
    raise RelocationFailed(function_index~, message="injected failure")
  }
  for index, function in artifact.functions {
    let offset = offsets[index]
    let function_index = function.identity.function_index
    if loaded.file is Some(file) {
      if function.relocations.is_empty() {
        continue
      }
      let start = file.size().to_int() - body_size + offset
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
        default_code_addresses~,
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
      prepare_body_link(object, function_index).link(
        function_index,
        base + offset.to_int64(),
        target => {
          lookup_relocation_address(target, default_code_addresses, resolved)
        },
      )
    }
    if bytes.length() != lengths[index] {
      raise RelocationFailed(
        function_index~,
        message="link plan does not match image layout",
      )
    }
    image.mut_view(start=offset).blit_from_array(bytes[:])
  }
  if failure == Some(Registration) {
    raise RegistrationFailed(function_index~, message="injected failure")
  }
  let functions : Array[InstalledFunction] = Array(
    capacity=artifact.functions.length(),
  )
  let mut max_func_index = -1
  let has_mapped_cold = loaded.file is Some(_) &&
    !loaded.layout.cold_slices.is_empty()
  for index, source in artifact.functions {
    if source.identity.function_index > max_func_index {
      max_func_index = source.identity.function_index
    }
    let has_cold_slice = has_mapped_cold &&
      index < loaded.layout.cold_slices.length() &&
      loaded.layout.cold_slices[index].length > 0
    let lazy_sources = if has_cold_slice {
      let slot = index
      Some(() => loaded.load_cold_function_sources(slot))
    } else {
      None
    }
    let lazy_diagnostics = if has_cold_slice {
      let slot = index
      Some(() => loaded.load_cold_function_diagnostics(slot))
    } else {
      None
    }
    functions.push(
      build_installed_function(
        source,
        base + offsets[index].to_int64(),
        lengths[index],
        lazy_sources~,
        lazy_diagnostics~,
      ),
    )
  }
  let by_func_index = if max_func_index >= 0 {
    let table = FixedArray::make(max_func_index + 1, -1)
    for slot, f in functions {
      let idx = f.identity.function_index
      if idx >= 0 {
        table[idx] = slot
      }
    }
    table
  } else {
    []
  }
  let imports = build_installed_imports(artifact, resolved)
  if failure == Some(Protection) {
    raise ProtectionFailed(function_index~)
  }
  if body_size > 0 {
    if !staged[0].finalize(if mapped { None } else { Some(image) }) {
      raise ProtectionFailed(function_index~)
    }
  }
  let installed = {
    executable_code: staged,
    imports,
    functions,
    by_func_index,
  }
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
  offset_hint~ : UInt32 = 0U,
  admit~ : (Int32) -> Unit raise JitInstallError = fn(_) { () },
) -> InstalledCode raise JitInstallError {
  install_artifact_with_failure(self, loaded, dispatch~, offset_hint~, admit~)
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
