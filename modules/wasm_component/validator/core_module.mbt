///|
priv enum CoreExternType {
  Func(@types.FuncType)
  Table(@types.TableType)
  Memory(@types.MemoryType)
  Global(@types.GlobalType)
  Tag(@types.FuncType)
}

///|
/// Core module type import signature extracted from the component core-type section.
priv struct CoreModuleTypeImport {
  mod_name : String
  name : String
  ty : CoreExternType
}

///|
/// Returns None when the index is out of bounds or for kinds we don't model yet.
fn core_func_type_of_idx(
  m : @types.Module,
  func_idx : Int32,
) -> @types.FuncType? {
  // The module here has not been validated -- this is what decides whether
  // it will be -- so a type index naming a struct is an answer of `None`,
  // not a crash (ISS-396). The `None` return was already the way to say
  // "cannot model this"; a wrong-kind index is one more of those.
  let mut imported = 0
  for imp in m.imports {
    if imp.desc is Func(tyidx) {
      if imported == func_idx {
        return m.func_type_at(tyidx)
      }
      imported += 1
    }
  }
  let local_idx = func_idx - imported
  if local_idx < 0 || local_idx >= m.funcs.length() {
    return None
  }
  let tyidx = m.funcs[local_idx]
  m.func_type_at(tyidx)
}

///|
fn core_table_type_of_idx(
  m : @types.Module,
  table_idx : Int32,
) -> @types.TableType? {
  let mut imported = 0
  for imp in m.imports {
    if imp.desc is Table(tt) {
      if imported == table_idx {
        return Some(tt)
      }
      imported += 1
    }
  }
  let local_idx = table_idx - imported
  if local_idx < 0 || local_idx >= m.tables.length() {
    return None
  }
  Some(m.tables[local_idx].type_)
}

///|
fn core_memory_type_of_idx(
  m : @types.Module,
  mem_idx : Int32,
) -> @types.MemoryType? {
  let mut imported = 0
  for imp in m.imports {
    if imp.desc is Memory(mt) {
      if imported == mem_idx {
        return Some(mt)
      }
      imported += 1
    }
  }
  let local_idx = mem_idx - imported
  if local_idx < 0 || local_idx >= m.memories.length() {
    return None
  }
  Some(m.memories[local_idx])
}

///|
fn core_global_type_of_idx(
  m : @types.Module,
  global_idx : Int32,
) -> @types.GlobalType? {
  let mut imported = 0
  for imp in m.imports {
    if imp.desc is Global(gt) {
      if imported == global_idx {
        return Some(gt)
      }
      imported += 1
    }
  }
  let local_idx = global_idx - imported
  if local_idx < 0 || local_idx >= m.globals.length() {
    return None
  }
  Some(m.globals[local_idx].type_)
}

///|
fn core_tag_type_of_idx(m : @types.Module, tag_idx : Int32) -> @types.FuncType? {
  let mut imported = 0
  for imp in m.imports {
    if imp.desc is Tag(type_idx) {
      if imported == tag_idx {
        return m.func_type_at(type_idx)
      }
      imported += 1
    }
  }
  let local_idx = tag_idx - imported
  if local_idx < 0 || local_idx >= m.tags.length() {
    return None
  }
  m.func_type_at(m.tags[local_idx].type_idx)
}

///|
fn core_export_type_of_module(
  m : @types.Module,
  ex : @types.Export,
) -> CoreExternType? {
  match ex.desc {
    Func(func_idx) =>
      match core_func_type_of_idx(m, func_idx) {
        Some(ft) => Some(Func(ft))
        None => None
      }
    Table(table_idx) =>
      core_table_type_of_idx(m, table_idx).map(fn(tt) { Table(tt) })
    Memory(mem_idx) =>
      core_memory_type_of_idx(m, mem_idx).map(fn(mt) { Memory(mt) })
    Global(global_idx) =>
      core_global_type_of_idx(m, global_idx).map(fn(gt) { Global(gt) })
    Tag(tag_idx) => core_tag_type_of_idx(m, tag_idx).map(ft => Tag(ft))
  }
}

///|
fn core_import_type_of_module(
  m : @types.Module,
  desc : @types.ImportDesc,
) -> CoreExternType? {
  match desc {
    Func(tyidx) =>
      match m.func_type_at(tyidx) {
        Some(ft) => Some(Func(ft))
        None => None
      }
    Table(tt) => Some(Table(tt))
    Memory(mt) => Some(Memory(mt))
    Global(gt) => Some(Global(gt))
    Tag(type_idx) => m.func_type_at(type_idx).map(ft => Tag(ft))
  }
}

///|
fn core_kind_of_extern_type(ty : CoreExternType) -> Int32 {
  match ty {
    Func(_) => 0x00
    Table(_) => 0x01
    Memory(_) => 0x02
    Global(_) => 0x03
    Tag(_) => 0x04
  }
}

///|
/// Core module import signature keyed by "<module>::<name>".
fn core_module_import_sig_of_module(
  m : @types.Module,
) -> Map[String, CoreExternType] {
  let out : Map[String, CoreExternType] = Map([])
  for imp in m.imports {
    if core_import_type_of_module(m, imp.desc) is Some(ty) {
      out.set("\{imp.mod_name}::\{imp.name}", ty)
    }
  }
  out
}

///|
fn core_module_import_sig_of_type(
  sig : Array[CoreModuleTypeImport],
) -> Map[String, CoreExternType] {
  let out : Map[String, CoreExternType] = Map([])
  for imp in sig {
    out.set("\{imp.mod_name}::\{imp.name}", imp.ty)
  }
  out
}

///|
fn CoreModuleIndexEntry::import_signature(
  self : CoreModuleIndexEntry,
) -> Map[String, CoreExternType]? {
  match self.definition {
    Some(module_) => Some(core_module_import_sig_of_module(module_))
    None => self.import_types.map(core_module_import_sig_of_type)
  }
}

///|
fn check_core_module_provider(
  module_name : String,
  field : String,
  expected : CoreExternType?,
  providers : Map[String, Int32],
  core_instances : Array[CoreInstanceIndexEntry],
) -> Unit raise ComponentValidationError {
  guard providers.get(module_name) is Some(index) else {
    raise CoreModuleError(
      "module import `\{module_name}::\{field}` not defined",
    )
  }
  guard core_instances.get(index) is Some(provider) else {
    raise InvalidCoreInstanceIndex(index)
  }
  guard expected is Some(expected) else { return }
  if provider.export_kinds is Some(kinds) {
    guard kinds.get(field) is Some(kind) else {
      raise CoreModuleError(
        "module import `\{module_name}::\{field}` not defined",
      )
    }
    if kind != core_kind_of_extern_type(expected) {
      raise CoreModuleError(
        "module import `\{module_name}::\{field}` has the wrong type",
      )
    }
  }
  if provider.export_types is Some(types) &&
    types.get(field) is Some(actual) &&
    !core_import_compatible(expected, actual) {
    raise CoreModuleError(
      "module import `\{module_name}::\{field}` has the wrong type",
    )
  }
}

///|
/// For core module types, imports are contravariant: a provided module may

///|
priv struct CoreTypeReader {
  data : Bytes
  mut pos : Int32
}

///|
fn CoreTypeReader::CoreTypeReader(data : Bytes) -> CoreTypeReader {
  { data, pos: 0, }
}

///|
fn CoreTypeReader::is_eof(self : CoreTypeReader) -> Bool {
  self.pos >= self.data.length()
}

///|
fn CoreTypeReader::read_u8(
  self : CoreTypeReader,
) -> Int32 raise ComponentValidationError {
  if self.pos >= self.data.length() {
    raise SectionParseError(3, "unexpected end of core type payload")
  }
  let b = self.data[self.pos].to_int()
  self.pos += 1
  b
}

///|
fn CoreTypeReader::read_leb_u32(
  self : CoreTypeReader,
) -> Int32 raise ComponentValidationError {
  @binary.read_u32(self, CoreTypeReader::read_u8, () => {
    SectionParseError(3, "leb128 too large")
  })
}

///|
fn CoreTypeReader::read_bytes(
  self : CoreTypeReader,
  n : Int32,
) -> Bytes raise ComponentValidationError {
  let start = self.pos
  if n < 0 || n > self.data.length() - start {
    raise SectionParseError(3, "unexpected end of core type payload")
  }
  self.pos += n
  self.data[start:self.pos].to_owned()
}

///|
fn CoreTypeReader::read_name(
  self : CoreTypeReader,
) -> String raise ComponentValidationError {
  let len = self.read_leb_u32()
  @utf8.decode(self.read_bytes(len), ignore_bom=false) catch {
    _ => raise SectionParseError(3, "invalid UTF-8")
  }
}

///|
fn CoreTypeReader::skip_func_type(
  self : CoreTypeReader,
) -> Unit raise ComponentValidationError {
  let form = self.read_u8()
  if form != 0x60 {
    raise UnsupportedSection(3, "unsupported core functype form: \{form}")
  }
  self.skip_func_type_body()
}

///|
fn CoreTypeReader::skip_func_type_body(
  self : CoreTypeReader,
) -> Unit raise ComponentValidationError {
  let nparams = self.read_leb_u32()
  for _i in 0..<nparams {
    self.read_core_valtype() |> ignore
  }
  let nresults = self.read_leb_u32()
  for _i in 0..<nresults {
    self.read_core_valtype() |> ignore
  }
}

///|
fn CoreTypeReader::read_core_valtype(
  self : CoreTypeReader,
) -> @types.ValueType raise ComponentValidationError {
  let op = self.read_u8()
  fn abstract_ref(
    heap : Int32,
    nullable : Bool,
  ) -> @types.ValueType raise ComponentValidationError {
    match @types.ValueType::from_abstract_heap_type(heap, nullable) {
      Some(value) => value
      None => raise UnsupportedSection(3, "unsupported core heap type: \{heap}")
    }
  }
  match op {
    0x7f => I32
    0x7e => I64
    0x7d => F32
    0x7c => F64
    0x7b => V128
    0x63 | 0x64 => {
      let mut heap = 0L
      let mut shift = 0
      while true {
        let byte = self.read_u8()
        let payload = byte & 0x7f
        if shift == 28 &&
          ((byte & 0x80) != 0 || (payload > 0x0f && payload < 0x70)) {
          raise SectionParseError(3, "heap type LEB128 out of range")
        }
        heap = heap | (payload.to_int64() << shift)
        shift += 7
        if (byte & 0x80) == 0 {
          if (byte & 0x40) != 0 {
            heap = heap | (-1L << shift)
          }
          break
        }
      }
      if heap >= 0L || heap < -64L {
        raise UnsupportedSection(
          3,
          "unsupported concrete core heap type: \{heap}",
        )
      }
      abstract_ref(heap.to_int(), op == 0x63)
    }
    _ => abstract_ref(op - 128, true)
  }
}

///|
fn CoreTypeReader::read_core_functype(
  self : CoreTypeReader,
) -> @types.FuncType raise ComponentValidationError {
  let form = self.read_u8()
  if form != 0x60 {
    raise UnsupportedSection(3, "unsupported core functype form: \{form}")
  }
  let nparams = self.read_leb_u32()
  let params : Array[@types.ValueType] = []
  for _i in 0..<nparams {
    params.push(self.read_core_valtype())
  }
  let nresults = self.read_leb_u32()
  let results : Array[@types.ValueType] = []
  for _i in 0..<nresults {
    results.push(self.read_core_valtype())
  }
  {
    params: ReadOnlyArray::from_array(params),
    results: ReadOnlyArray::from_array(results),
  }
}

///|
fn CoreTypeReader::read_extern_type_sig(
  self : CoreTypeReader,
  kind : Int32,
  func_types : Array[@types.FuncType?],
  func_type_bound : Int32,
  capture : Bool,
) -> CoreExternType? raise ComponentValidationError {
  match kind {
    0x00 => {
      let idx = self.read_leb_u32()
      if idx < 0 || idx >= func_type_bound {
        raise SectionParseError(3, "type index out of bounds")
      }
      func_types.get(idx).bind(ty => ty).map(ft => Func(ft))
    }
    0x01 => {
      // tabletype: elemtype + limits
      let elem_ty = self.read_core_valtype()
      let flags = self.read_u8()
      let min = self.read_leb_u32()
      let max = if (flags & 0x01) != 0 {
        Some(self.read_leb_u32())
      } else {
        None
      }
      if !capture {
        return None
      }
      let limits : @types.Limits = {
        min: min.to_int64(),
        max: match max {
          Some(v) => Some(v.to_int64())
          None => None
        },
      }
      Some(Table({ elem_type: elem_ty, limits, is_table64: false, }))
    }
    0x02 => {
      // memtype: flags + limits (track memory64 when present)
      let flags = self.read_u8()
      let min = self.read_leb_u32()
      if min > 65536 {
        raise SectionParseError(3, "memory size out of bounds")
      }
      let max = if (flags & 0x01) != 0 {
        let maxv = self.read_leb_u32()
        if maxv > 65536 || maxv < min {
          raise SectionParseError(3, "memory size out of bounds")
        }
        Some(maxv)
      } else {
        None
      }
      if !capture {
        return None
      }
      let limits : @types.Limits = {
        min: min.to_int64(),
        max: match max {
          Some(v) => Some(v.to_int64())
          None => None
        },
      }
      let is_memory64 = (flags & 0x04) != 0
      Some(
        Memory({
          limits,
          is_memory64,
          is_shared: (flags & 0x02) != 0,
          page_size_log2: 16,
        }),
      )
    }
    0x03 => {
      // globaltype: valtype + mut
      let vt = self.read_core_valtype()
      let mut_ = self.read_u8()
      let mutable = mut_ != 0
      if capture {
        Some(Global({ value_type: vt, mutable, }))
      } else {
        None
      }
    }
    0x04 => {
      if self.read_u8() != 0 {
        raise SectionParseError(3, "invalid tag attribute")
      }
      let idx = self.read_leb_u32()
      if idx < 0 || idx >= func_type_bound {
        raise SectionParseError(3, "type index out of bounds")
      }
      func_types.get(idx).bind(ty => ty).map(ft => Tag(ft))
    }
    _ => raise SectionParseError(3, "unknown core extern kind: \{kind}")
  }
}

///|
priv enum CoreTypeProjection {
  KindsOnly
  SignaturesOnly
  Complete
}

///|
priv struct CoreModuleTypeSignature {
  imports : Array[CoreModuleTypeImport]
  export_kinds : Map[String, Int32]
  export_types : Map[String, CoreExternType]
  detail_error : ComponentValidationError?
}

///|
fn CoreTypeReader::read_module_type(
  r : CoreTypeReader,
  max_outer_depth : Int32,
  current_core_type_bound : Int32,
  outer_core_type_bounds : Array[Int32],
  projection : CoreTypeProjection,
) -> CoreModuleTypeSignature raise ComponentValidationError {
  let ndecls = r.read_leb_u32()
  let seen_imports : Map[(String, String), Int32] = Map([])
  let imports : Array[CoreModuleTypeImport] = []
  let export_types : Map[String, CoreExternType] = Map([])
  let export_kinds : Map[String, Int32] = Map([])
  let func_types : Array[@types.FuncType?] = []
  let capture = !(projection is KindsOnly)
  let mut func_type_bound = 0
  let mut detail_error = None

  fn read_extern(
    kind : Int32,
    bound : Int32,
  ) -> CoreExternType? raise ComponentValidationError {
    let ty = r.read_extern_type_sig(kind, func_types, bound, capture)
    let detail = match ty {
      Some(Table(table)) =>
        match table.elem_type {
          I32 | I64 | F32 | F64 | V128 =>
            Some(SectionParseError(3, "table element type must be a reference"))
          _ => None
        }
      Some(Tag(ft)) if !ft.results.is_empty() =>
        Some(SectionParseError(3, "tag type must not return values"))
      _ => None
    }
    if detail is Some(error) {
      if projection is SignaturesOnly {
        raise error
      }
      if detail_error is None {
        detail_error = Some(error)
      }
    }
    ty
  }

  for _i in 0..<ndecls {
    let tag = r.read_u8()
    match tag {
      0x00 => {
        let mod_name = r.read_name()
        let name = r.read_name()
        let key = (mod_name, name)
        if seen_imports.get(key) is Some(_) {
          raise SectionParseError(3, "duplicate import name")
        }
        seen_imports.set(key, 1)
        let kind = r.read_u8()
        match read_extern(kind, func_type_bound) {
          Some(ty) => imports.push({ mod_name, name, ty, })
          None => ()
        }
      }
      0x01 => {
        if capture {
          func_types.push(Some(r.read_core_functype()))
        } else {
          r.skip_func_type()
        }
        func_type_bound += 1
      }
      0x02 => {
        // Alias declarations inside module types.
        let sort = r.read_u8()
        if sort == 0x10 {
          // Aliasing a core type introduces a new function-type index (we don't
          // currently resolve its signature here).
          if capture {
            func_types.push(None)
          }
          func_type_bound += 1
        }
        let target_tag = r.read_u8()
        match target_tag {
          0x01 => {
            let depth = r.read_leb_u32()
            let idx = r.read_leb_u32()
            if max_outer_depth >= 0 {
              if depth > max_outer_depth {
                raise SectionParseError(3, "outer alias depth out of bounds")
              }
              // wasm-tools expects out-of-bounds outer indices to be rejected
              // even when we don't fully resolve the aliased core type.
              if sort == 0x10 {
                let bound = if depth <= 1 {
                  current_core_type_bound
                } else if depth - 2 < outer_core_type_bounds.length() {
                  outer_core_type_bounds[depth - 2]
                } else {
                  raise SectionParseError(3, "outer alias depth out of bounds")
                }
                if idx < 0 || idx >= bound {
                  raise SectionParseError(3, "type index out of bounds")
                }
              }
            }
          }
          _ =>
            raise SectionParseError(
              3,
              "unknown module alias target: \{target_tag}",
            )
        }
      }
      0x03 => {
        let name = r.read_name()
        let kind = r.read_u8()
        let ty = read_extern(kind, func_type_bound)
        if !(projection is SignaturesOnly) || ty is Some(_) {
          if export_kinds.get(name) is Some(_) {
            raise SectionParseError(3, "duplicate export name")
          }
          export_kinds.set(name, kind)
          if ty is Some(signature) {
            export_types.set(name, signature)
          }
        }
      }
      _ => raise SectionParseError(3, "unknown module type decl tag: \{tag}")
    }
  }
  { imports, export_kinds, export_types, detail_error, }
}

///|
fn skip_prefixed_core_subtype(
  r : CoreTypeReader,
) -> Unit raise ComponentValidationError {
  if r.read_u8() != 0x50 {
    raise SectionParseError(3, "invalid prefixed core subtype")
  }
  let supertype_count = r.read_leb_u32()
  for _ in 0..<supertype_count {
    r.read_leb_u32() |> ignore
  }
  if r.read_u8() != 0x60 {
    raise UnsupportedSection(3, "unsupported core subtype")
  }
  r.skip_func_type_body()
}

///|
fn CoreTypeReader::read_component_core_type(
  r : CoreTypeReader,
  max_outer_depth : Int32,
  current_core_type_bound : Int32,
  outer_core_type_bounds : Array[Int32],
  projection : CoreTypeProjection,
  allow_prefixed~ : Bool,
) -> CoreModuleTypeSignature? raise ComponentValidationError {
  match r.read_u8() {
    0x50 =>
      Some(
        r.read_module_type(
          max_outer_depth, current_core_type_bound, outer_core_type_bounds, projection,
        ),
      )
    0x60 => {
      r.skip_func_type_body()
      None
    }
    0x00 if allow_prefixed => {
      skip_prefixed_core_subtype(r)
      None
    }
    op => raise UnsupportedSection(3, "unsupported core type opcode: \{op}")
  }
}

///|
fn parse_core_type_section(
  payload : Bytes,
  max_outer_depth : Int32,
  base_core_type_bound : Int32,
  outer_core_type_bounds : Array[Int32],
) -> Array[CoreModuleTypeSignature?] raise ComponentValidationError {
  let r = CoreTypeReader::CoreTypeReader(payload)
  let n = r.read_leb_u32()
  let signatures : Array[CoreModuleTypeSignature?] = []
  for i in 0..<n {
    signatures.push(
      r.read_component_core_type(
        max_outer_depth,
        base_core_type_bound + i,
        outer_core_type_bounds,
        Complete,
        allow_prefixed=true,
      ),
    )
  }
  if !r.is_eof() {
    raise SectionParseError(3, "trailing bytes in core type section")
  }
  // The structural pass used to finish before detailed table/tag checks.
  // Preserve that error ordering while decoding the section only once.
  for signature in signatures {
    if signature is Some(signature) && signature.detail_error is Some(error) {
      raise error
    }
  }
  signatures
}

///|
fn parse_single_component_core_type(
  payload : Bytes,
  max_outer_depth : Int32,
  current_core_type_bound : Int32,
  outer_core_type_bounds : Array[Int32],
  projection : CoreTypeProjection,
  allow_prefixed~ : Bool,
) -> CoreModuleTypeSignature? raise ComponentValidationError {
  let r = CoreTypeReader::CoreTypeReader(payload)
  let signature = r.read_component_core_type(
    max_outer_depth,
    current_core_type_bound,
    outer_core_type_bounds,
    projection,
    allow_prefixed~,
  )
  if !r.is_eof() {
    raise SectionParseError(3, "trailing bytes in core type payload")
  }
  signature
}

///|
fn validate_single_core_type(
  payload : Bytes,
  current_core_type_bound : Int32,
  outer_core_type_bounds : Array[Int32],
) -> CoreModuleTypeSignature? raise ComponentValidationError {
  // Depths 0 and 1 target the current component's core-type space.
  parse_single_component_core_type(
    payload,
    outer_core_type_bounds.length() + 1,
    current_core_type_bound,
    outer_core_type_bounds,
    KindsOnly,
    allow_prefixed=true,
  )
}

///|
priv struct CoreModuleRequirement {
  imports : Map[String, CoreExternType]
  exports : Map[String, Int32]
  export_types : Map[String, CoreExternType]
}

///|
fn CoreModuleTypeSignature::requirement(
  self : CoreModuleTypeSignature,
) -> CoreModuleRequirement {
  {
    imports: core_module_import_sig_of_type(self.imports),
    exports: self.export_kinds,
    export_types: self.export_types,
  }
}

///|
fn componenttype_import_core_modules(
  decls : Array[@component.ComponentDecl],
  core_type_outers~ : Array[Array[CoreModuleTypeSignature?]] = [],
) -> Map[String, CoreModuleRequirement] raise ComponentValidationError {
  let core_types : Array[CoreModuleTypeSignature?] = []
  for decl in decls {
    match decl {
      CoreType(bytes) =>
        core_types.push(
          parse_single_component_core_type(
            bytes,
            -1,
            core_types.length(),
            [],
            SignaturesOnly,
            allow_prefixed=false,
          ),
        )
      AliasOuter(0x110, count, idx) => {
        let aliased = if count == 0 {
          core_types.get(idx).bind(v => v)
        } else if count >= 1 {
          core_type_outers
          .get(count - 1)
          .bind(scope => scope.get(idx))
          .bind(v => v)
        } else {
          None
        }
        core_types.push(aliased)
      }
      _ => ()
    }
  }
  let requirements : Map[String, CoreModuleRequirement] = Map([])
  for decl in decls {
    if decl is Import(name, _, CoreModuleType(index)) {
      let sig_opt = if index >= 0 && index < core_types.length() {
        core_types[index]
      } else {
        core_type_outers.get(0).bind(scope => scope.get(index)).bind(v => v)
      }
      if sig_opt is Some(signature) {
        requirements.set(name, signature.requirement())
      }
    }
  }
  requirements
}
