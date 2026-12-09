///|
priv struct CoreFuncEntry {
  ft : @types.FuncType
  subtypes : Array[@types.SubType?]
}

///|
priv enum CoreExternType {
  Func(CoreFuncEntry)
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
fn module_subtypes_table(m : @types.Module) -> Array[@types.SubType?] {
  [
    for st in m.types => Some(st)
  ]
}

///|
fn core_export_type_of_module(
  m : @types.Module,
  ex : @types.Export,
  subtypes : Array[@types.SubType?],
) -> CoreExternType? {
  match ex.desc {
    Func(func_idx) =>
      match core_func_type_of_idx(m, func_idx) {
        Some(ft) => Some(Func({ ft, subtypes, }))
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
  subtypes : Array[@types.SubType?],
) -> CoreExternType? {
  match desc {
    Func(tyidx) =>
      match m.func_type_at(tyidx) {
        Some(ft) => Some(Func({ ft, subtypes, }))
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
  let subtypes = module_subtypes_table(m)
  for imp in m.imports {
    if core_import_type_of_module(m, imp.desc, subtypes) is Some(ty) {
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
fn concrete_ref_valtype(
  idx : Int32,
  nullable : Bool,
  subtypes : Array[@types.SubType?],
) -> @types.ValueType {
  match subtypes.get(idx).bind(v => v) {
    Some(st) =>
      match st.composite {
        Func(_) =>
          if nullable {
            RefNullFuncTyped(idx)
          } else {
            RefFuncTyped(idx)
          }
        Array(_) => if nullable { RefNullArray(idx) } else { RefArray(idx) }
        Cont(_) =>
          if nullable {
            RefNullContTyped(idx)
          } else {
            RefContTyped(idx)
          }
        Struct(_) => if nullable { RefNullStruct(idx) } else { RefStruct(idx) }
      }
    None => if nullable { RefNullStruct(idx) } else { RefStruct(idx) }
  }
}

///|
fn fixup_concrete_valtype(
  vt : @types.ValueType,
  subtypes : Array[@types.SubType?],
) -> @types.ValueType {
  match vt {
    RefStruct(idx) => concrete_ref_valtype(idx, false, subtypes)
    RefNullStruct(idx) => concrete_ref_valtype(idx, true, subtypes)
    _ => vt
  }
}

///|
fn fixup_concrete_fieldtype(
  ft : @types.FieldType,
  subtypes : Array[@types.SubType?],
) -> @types.FieldType {
  match ft.storage_type {
    Val(vt) =>
      {
        storage_type: Val(fixup_concrete_valtype(vt, subtypes)),
        mutable: ft.mutable,
      }
    Packed(_) => ft
  }
}

///|
fn fixup_concrete_subtype(
  st : @types.SubType,
  subtypes : Array[@types.SubType?],
) -> @types.SubType {
  let composite : @types.CompositeType = match st.composite {
    Func(ft) =>
      Func({
        params: ReadOnlyArray::from_array(
          [
            for p in ft.params => fixup_concrete_valtype(p, subtypes)
          ],
        ),
        results: ReadOnlyArray::from_array(
          [
            for r in ft.results => fixup_concrete_valtype(r, subtypes)
          ],
        ),
      })
    Struct(s) =>
      Struct({
        fields: ReadOnlyArray::from_array(
          [
            for f in s.fields => fixup_concrete_fieldtype(f, subtypes)
          ],
        ),
      })
    Array(a) =>
      Array({ element: fixup_concrete_fieldtype(a.element, subtypes), })
    Cont(idx) => Cont(idx)
  }
  { ..st, composite, }
}

///|
fn CoreTypeReader::read_s33(
  self : CoreTypeReader,
) -> Int64 raise ComponentValidationError {
  let mut value = 0L
  let mut shift = 0
  while true {
    let byte = self.read_u8()
    let payload = byte & 0x7f
    if shift == 28 && ((byte & 0x80) != 0 || (payload > 0x0f && payload < 0x70)) {
      raise SectionParseError(3, "heap type LEB128 out of range")
    }
    value = value | (payload.to_int64() << shift)
    shift += 7
    if (byte & 0x80) == 0 {
      if (byte & 0x40) != 0 {
        value = value | (-1L << shift)
      }
      break
    }
  }
  value
}

///|
fn CoreTypeReader::read_core_valtype_with_op(
  self : CoreTypeReader,
  op : Int32,
  subtypes : Array[@types.SubType?],
  module_mask : Array[Bool],
  type_bound : Int32,
  check_bounds : Bool,
) -> @types.ValueType raise ComponentValidationError {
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
      let heap = self.read_s33()
      if heap >= 0L {
        if heap > 0x7FFF_FFFFL {
          raise SectionParseError(3, "heap type LEB128 out of range")
        }
        let idx = heap.to_int()
        if check_bounds && idx >= type_bound {
          raise SectionParseError(
            3,
            "unknown type \{idx}: type index out of bounds",
          )
        }
        if idx < module_mask.length() && module_mask[idx] {
          raise SectionParseError(
            3,
            "type index \{idx} is a module type, not a sub type",
          )
        }
        return concrete_ref_valtype(idx, op == 0x63, subtypes)
      }
      if heap < -64L {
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
fn CoreTypeReader::read_core_valtype(
  self : CoreTypeReader,
  subtypes : Array[@types.SubType?],
  module_mask : Array[Bool],
  type_bound : Int32,
  check_bounds : Bool,
) -> @types.ValueType raise ComponentValidationError {
  let op = self.read_u8()
  self.read_core_valtype_with_op(
    op, subtypes, module_mask, type_bound, check_bounds,
  )
}

///|
fn CoreTypeReader::read_core_fieldtype(
  self : CoreTypeReader,
  subtypes : Array[@types.SubType?],
  module_mask : Array[Bool],
  type_bound : Int32,
  check_bounds : Bool,
) -> @types.FieldType raise ComponentValidationError {
  let op = self.read_u8()
  let storage_type : @types.StorageType = match op {
    0x78 => Packed(I8)
    0x77 => Packed(I16)
    _ =>
      Val(
        self.read_core_valtype_with_op(
          op, subtypes, module_mask, type_bound, check_bounds,
        ),
      )
  }
  let mut_byte = self.read_u8()
  if mut_byte != 0x00 && mut_byte != 0x01 {
    raise SectionParseError(3, "invalid field mutability: \{mut_byte}")
  }
  { storage_type, mutable: mut_byte != 0, }
}

///|
fn CoreTypeReader::read_core_functype_body(
  self : CoreTypeReader,
  subtypes : Array[@types.SubType?],
  module_mask : Array[Bool],
  type_bound : Int32,
  check_bounds : Bool,
) -> @types.FuncType raise ComponentValidationError {
  let nparams = self.read_leb_u32()
  let params : Array[@types.ValueType] = []
  for _i in 0..<nparams {
    params.push(
      self.read_core_valtype(subtypes, module_mask, type_bound, check_bounds),
    )
  }
  let nresults = self.read_leb_u32()
  let results : Array[@types.ValueType] = []
  for _i in 0..<nresults {
    results.push(
      self.read_core_valtype(subtypes, module_mask, type_bound, check_bounds),
    )
  }
  {
    params: ReadOnlyArray::from_array(params),
    results: ReadOnlyArray::from_array(results),
  }
}

///|
fn CoreTypeReader::read_core_composite_type(
  self : CoreTypeReader,
  op : Int32,
  subtypes : Array[@types.SubType?],
  module_mask : Array[Bool],
  type_bound : Int32,
  check_bounds : Bool,
) -> @types.CompositeType raise ComponentValidationError {
  match op {
    0x60 =>
      Func(
        self.read_core_functype_body(
          subtypes, module_mask, type_bound, check_bounds,
        ),
      )
    0x5f => {
      let nfields = self.read_leb_u32()
      let fields : Array[@types.FieldType] = []
      for _ in 0..<nfields {
        fields.push(
          self.read_core_fieldtype(
            subtypes, module_mask, type_bound, check_bounds,
          ),
        )
      }
      Struct({ fields: ReadOnlyArray::from_array(fields), })
    }
    0x5e =>
      Array({
        element: self.read_core_fieldtype(
          subtypes, module_mask, type_bound, check_bounds,
        ),
      })
    0x5d => {
      let idx = self.read_s33()
      if idx < 0L || idx > 0x7FFF_FFFFL {
        raise SectionParseError(3, "invalid continuation type index")
      }
      let target = idx.to_int()
      if check_bounds && target >= type_bound {
        raise SectionParseError(
          3,
          "unknown type \{target}: type index out of bounds",
        )
      }
      Cont(target)
    }
    _ => raise UnsupportedSection(3, "unsupported core composite opcode: \{op}")
  }
}

///|
fn CoreTypeReader::read_core_subtype_after_op(
  self : CoreTypeReader,
  op : Int32,
  subtypes : Array[@types.SubType?],
  module_mask : Array[Bool],
  self_idx : Int32,
  type_bound : Int32,
  check_bounds : Bool,
) -> @types.SubType raise ComponentValidationError {
  match op {
    0x50 | 0x4f => {
      let final_ = op == 0x4f
      let supertype_count = self.read_leb_u32()
      if supertype_count > 1 {
        raise SectionParseError(3, "too many supertypes")
      }
      let supertypes : Array[Int32] = []
      for _ in 0..<supertype_count {
        let sup = self.read_leb_u32()
        if check_bounds && (sup < 0 || sup >= self_idx) {
          raise SectionParseError(
            3,
            "unknown type \{sup}: type index out of bounds",
          )
        }
        if sup >= 0 && sup < module_mask.length() && module_mask[sup] {
          raise SectionParseError(
            3,
            "type index \{sup} is a module type, not a sub type",
          )
        }
        if subtypes.get(sup).bind(v => v) is Some(sup_st) && sup_st.final_ {
          raise SectionParseError(3, "sub type cannot subtype a final type")
        }
        supertypes.push(sup)
      }
      let comp_op = self.read_u8()
      let composite = self.read_core_composite_type(
        comp_op, subtypes, module_mask, type_bound, check_bounds,
      )
      { final_, supertypes: ReadOnlyArray::from_array(supertypes), composite, }
    }
    _ => {
      let composite = self.read_core_composite_type(
        op, subtypes, module_mask, type_bound, check_bounds,
      )
      { final_: true, supertypes: [], composite, }
    }
  }
}

///|
fn CoreTypeReader::read_extern_type_sig(
  self : CoreTypeReader,
  kind : Int32,
  local_subtypes : Array[@types.SubType?],
  local_entries : Array[(@types.SubType, Array[@types.SubType?]?)?],
) -> CoreExternType? raise ComponentValidationError {
  let type_bound = local_entries.length()
  let empty_mask : Array[Bool] = []
  match kind {
    0x00 => {
      let idx = self.read_leb_u32()
      if idx < 0 || idx >= type_bound {
        raise SectionParseError(3, "type index out of bounds")
      }
      match local_entries[idx] {
        Some((st, override_subtypes)) =>
          match st.composite {
            Func(ft) =>
              Some(
                Func({
                  ft,
                  subtypes: override_subtypes.unwrap_or(local_subtypes),
                }),
              )
            _ =>
              raise SectionParseError(
                3,
                "type index \{idx} is not a function type",
              )
          }
        None => None
      }
    }
    0x01 => {
      let elem_ty = self.read_core_valtype(
        local_subtypes, empty_mask, type_bound, true,
      )
      let flags = self.read_u8()
      let min = self.read_leb_u32()
      let max = if (flags & 0x01) != 0 {
        Some(self.read_leb_u32())
      } else {
        None
      }
      let limits : @types.Limits = {
        min: min.to_int64(),
        max: max.map(v => v.to_int64()),
      }
      Some(Table({ elem_type: elem_ty, limits, is_table64: false, }))
    }
    0x02 => {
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
      let limits : @types.Limits = {
        min: min.to_int64(),
        max: max.map(v => v.to_int64()),
      }
      Some(
        Memory({
          limits,
          is_memory64: (flags & 0x04) != 0,
          is_shared: (flags & 0x02) != 0,
          page_size_log2: 16,
        }),
      )
    }
    0x03 => {
      let vt = self.read_core_valtype(
        local_subtypes, empty_mask, type_bound, true,
      )
      let mutable = self.read_u8() != 0
      Some(Global({ value_type: vt, mutable, }))
    }
    0x04 => {
      if self.read_u8() != 0 {
        raise SectionParseError(3, "invalid tag attribute")
      }
      let idx = self.read_leb_u32()
      if idx < 0 || idx >= type_bound {
        raise SectionParseError(3, "type index out of bounds")
      }
      match local_entries[idx] {
        Some((st, _)) =>
          match st.composite {
            Func(ft) => Some(Tag(ft))
            _ =>
              raise SectionParseError(
                3,
                "type index \{idx} is not a function type",
              )
          }
        None => None
      }
    }
    _ => raise SectionParseError(3, "unknown core extern kind: \{kind}")
  }
}

///|
priv struct CoreModuleTypeSignature {
  imports : Array[CoreModuleTypeImport]
  export_kinds : Map[String, Int32]
  export_types : Map[String, CoreExternType]
  detail_error : ComponentValidationError?
}

///|
priv enum CoreTypeEntry {
  Module(CoreModuleTypeSignature)
  Sub(@types.SubType, Array[@types.SubType?])
}

///|
fn resolve_aliased_core_subtype(
  depth : Int32,
  idx : Int32,
  local_entries : Array[(@types.SubType, Array[@types.SubType?]?)?],
  current_core_types : Array[CoreTypeEntry?],
  outer_core_types : Array[Array[CoreTypeEntry?]],
  check_outer_bounds~ : Bool,
) -> (@types.SubType, Array[@types.SubType?]?)? raise ComponentValidationError {
  if depth == 0 {
    if check_outer_bounds && (idx < 0 || idx >= local_entries.length()) {
      raise SectionParseError(3, "type index out of bounds")
    }
    return local_entries.get(idx).bind(v => v)
  }
  let target_scope = if depth == 1 {
    Some(current_core_types)
  } else {
    outer_core_types.get(depth - 2)
  }
  match target_scope {
    Some(scope) => {
      if check_outer_bounds && (idx < 0 || idx >= scope.length()) {
        raise SectionParseError(3, "type index out of bounds")
      }
      match scope.get(idx).bind(v => v) {
        Some(Sub(st, subtypes)) => Some((st, Some(subtypes)))
        Some(Module(_)) =>
          raise UnsupportedSection(
            3, "aliasing core module types into a core module's types index space",
          )
        None => None
      }
    }
    None =>
      if check_outer_bounds {
        raise SectionParseError(3, "outer alias depth out of bounds")
      } else {
        None
      }
  }
}

///|
fn CoreTypeReader::read_module_type(
  r : CoreTypeReader,
  current_core_types : Array[CoreTypeEntry?],
  outer_core_types : Array[Array[CoreTypeEntry?]],
  check_outer_bounds~ : Bool,
) -> CoreModuleTypeSignature raise ComponentValidationError {
  let ndecls = r.read_leb_u32()
  let seen_imports : Map[(String, String), Int32] = Map([])
  let imports : Array[CoreModuleTypeImport] = []
  let export_types : Map[String, CoreExternType] = Map([])
  let export_kinds : Map[String, Int32] = Map([])
  let local_subtypes : Array[@types.SubType?] = []
  let local_entries : Array[(@types.SubType, Array[@types.SubType?]?)?] = []
  let empty_mask : Array[Bool] = []
  let mut detail_error = None
  let max_outer_depth = outer_core_types.length() + 1

  fn read_extern(
    kind : Int32,
  ) -> CoreExternType? raise ComponentValidationError {
    let ty = r.read_extern_type_sig(kind, local_subtypes, local_entries)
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
    if detail is Some(error) && detail_error is None {
      detail_error = Some(error)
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
        if read_extern(kind) is Some(ty) {
          imports.push({ mod_name, name, ty, })
        }
      }
      0x01 => {
        let op = r.read_u8()
        if op == 0x4e {
          let rec_len = r.read_leb_u32()
          let rec_start = local_subtypes.length()
          let type_bound = rec_start + rec_len
          for _ in 0..<rec_len {
            local_subtypes.push(None)
            local_entries.push(None)
          }
          for j in 0..<rec_len {
            let st = r.read_core_subtype_after_op(
              r.read_u8(),
              local_subtypes,
              empty_mask,
              rec_start + j,
              type_bound,
              true,
            )
            local_subtypes[rec_start + j] = Some(st)
          }
          for j in 0..<rec_len {
            if local_subtypes[rec_start + j] is Some(st) {
              let fixed = fixup_concrete_subtype(st, local_subtypes)
              local_subtypes[rec_start + j] = Some(fixed)
              local_entries[rec_start + j] = Some((fixed, None))
            }
          }
        } else {
          let self_idx = local_subtypes.length()
          local_subtypes.push(None)
          local_entries.push(None)
          let st = r.read_core_subtype_after_op(
            op,
            local_subtypes,
            empty_mask,
            self_idx,
            self_idx + 1,
            true,
          )
          local_subtypes[self_idx] = Some(st)
          let fixed = fixup_concrete_subtype(st, local_subtypes)
          local_subtypes[self_idx] = Some(fixed)
          local_entries[self_idx] = Some((fixed, None))
        }
      }
      0x02 => {
        let sort = r.read_u8()
        let target_tag = r.read_u8()
        match target_tag {
          0x01 => {
            let depth = r.read_leb_u32()
            let idx = r.read_leb_u32()
            if check_outer_bounds && (depth < 0 || depth > max_outer_depth) {
              raise SectionParseError(3, "outer alias depth out of bounds")
            }
            if sort == 0x10 {
              let resolved = resolve_aliased_core_subtype(
                depth,
                idx,
                local_entries,
                current_core_types,
                outer_core_types,
                check_outer_bounds~,
              )
              local_subtypes.push(resolved.map(pair => pair.0))
              local_entries.push(resolved)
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
        let ty = read_extern(kind)
        if export_kinds.get(name) is Some(_) {
          raise SectionParseError(3, "duplicate export name")
        }
        export_kinds.set(name, kind)
        if ty is Some(signature) {
          export_types.set(name, signature)
        }
      }
      _ => raise SectionParseError(3, "unknown module type decl tag: \{tag}")
    }
  }
  { imports, export_kinds, export_types, detail_error, }
}

///|
fn CoreTypeReader::read_component_core_type_group(
  r : CoreTypeReader,
  current_core_types : Array[CoreTypeEntry?],
  outer_core_types : Array[Array[CoreTypeEntry?]],
  allow_prefixed~ : Bool,
  check_outer_bounds~ : Bool,
) -> Array[CoreTypeEntry] raise ComponentValidationError {
  let op = r.read_u8()
  if op == 0x50 {
    return [
      Module(
        r.read_module_type(
          current_core_types,
          outer_core_types,
          check_outer_bounds~,
        ),
      ),
    ]
  }
  let local_subtypes : Array[@types.SubType?] = []
  let module_mask : Array[Bool] = []
  for entry in current_core_types {
    match entry {
      Some(Sub(st, _)) => {
        local_subtypes.push(Some(st))
        module_mask.push(false)
      }
      Some(Module(_)) => {
        local_subtypes.push(None)
        module_mask.push(true)
      }
      None => {
        local_subtypes.push(None)
        module_mask.push(false)
      }
    }
  }
  let rec_start = local_subtypes.length()
  if op == 0x4e {
    let rec_len = r.read_leb_u32()
    let type_bound = rec_start + rec_len
    for _ in 0..<rec_len {
      local_subtypes.push(None)
      module_mask.push(false)
    }
    for j in 0..<rec_len {
      let st = r.read_core_subtype_after_op(
        r.read_u8(),
        local_subtypes,
        module_mask,
        rec_start + j,
        type_bound,
        check_outer_bounds,
      )
      local_subtypes[rec_start + j] = Some(st)
    }
    let out : Array[CoreTypeEntry] = []
    for j in 0..<rec_len {
      if local_subtypes[rec_start + j] is Some(st) {
        let fixed = fixup_concrete_subtype(st, local_subtypes)
        local_subtypes[rec_start + j] = Some(fixed)
        out.push(Sub(fixed, local_subtypes))
      }
    }
    return out
  }
  let sub_op = if op == 0x00 {
    if !allow_prefixed {
      raise UnsupportedSection(3, "unsupported core type opcode: 0")
    }
    let next_op = r.read_u8()
    if next_op != 0x50 && next_op != 0x4f {
      raise SectionParseError(3, "invalid prefixed core subtype")
    }
    next_op
  } else {
    op
  }
  local_subtypes.push(None)
  module_mask.push(false)
  let st = r.read_core_subtype_after_op(
    sub_op,
    local_subtypes,
    module_mask,
    rec_start,
    rec_start + 1,
    check_outer_bounds,
  )
  local_subtypes[rec_start] = Some(st)
  let fixed = fixup_concrete_subtype(st, local_subtypes)
  local_subtypes[rec_start] = Some(fixed)
  [Sub(fixed, local_subtypes)]
}

///|
fn parse_core_type_section(
  payload : Bytes,
  existing_core_types : Array[CoreTypeEntry?],
  outer_core_types : Array[Array[CoreTypeEntry?]],
) -> Array[CoreTypeEntry?] raise ComponentValidationError {
  let r = CoreTypeReader::CoreTypeReader(payload)
  let n = r.read_leb_u32()
  let local_core_types : Array[CoreTypeEntry?] = [..existing_core_types]
  let entries : Array[CoreTypeEntry?] = []
  for _ in 0..<n {
    let group = r.read_component_core_type_group(
      local_core_types,
      outer_core_types,
      allow_prefixed=true,
      check_outer_bounds=true,
    )
    for item in group {
      let entry = Some(item)
      local_core_types.push(entry)
      entries.push(entry)
    }
  }
  if !r.is_eof() {
    raise SectionParseError(3, "trailing bytes in core type section")
  }
  // Preserve structural-before-detail error ordering across the section.
  for entry in entries {
    if entry is Some(Module(sig)) && sig.detail_error is Some(error) {
      raise error
    }
  }
  entries
}

///|
fn parse_single_component_core_type(
  payload : Bytes,
  current_core_types : Array[CoreTypeEntry?],
  outer_core_types : Array[Array[CoreTypeEntry?]],
  allow_prefixed~ : Bool,
  check_outer_bounds~ : Bool,
  raise_detail_error~ : Bool,
) -> Array[CoreTypeEntry] raise ComponentValidationError {
  let r = CoreTypeReader::CoreTypeReader(payload)
  let group = r.read_component_core_type_group(
    current_core_types,
    outer_core_types,
    allow_prefixed~,
    check_outer_bounds~,
  )
  if !r.is_eof() {
    raise SectionParseError(3, "trailing bytes in core type payload")
  }
  if raise_detail_error {
    for entry in group {
      if entry is Module(sig) && sig.detail_error is Some(err) {
        raise err
      }
    }
  }
  group
}
