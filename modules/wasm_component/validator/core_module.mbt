///|
priv struct CoreFuncEntry {
  ft : @types.FuncType
  type_idx : Int32?
  subtypes : Array[@types.SubType?]
  rec_groups : Array[Int32]
}

///|
fn CoreFuncEntry::plain(ft : @types.FuncType) -> CoreFuncEntry {
  { ft, type_idx: None, subtypes: [], rec_groups: [], }
}

///|
priv struct CoreTableEntry {
  tt : @types.TableType
  subtypes : Array[@types.SubType?]
  rec_groups : Array[Int32]
}

///|
priv struct CoreGlobalEntry {
  gt : @types.GlobalType
  subtypes : Array[@types.SubType?]
  rec_groups : Array[Int32]
}

///|
priv enum CoreExternType {
  Func(CoreFuncEntry)
  Table(CoreTableEntry)
  Memory(@types.MemoryType)
  Global(CoreGlobalEntry)
  Tag(CoreFuncEntry)
}

///|
/// Core module type import signature extracted from the component core-type section.
priv struct CoreModuleTypeImport {
  mod_name : String
  name : String
  ty : CoreExternType
}

///|
fn core_func_type_and_idx_of_func(
  m : @types.Module,
  func_idx : Int32,
) -> (@types.FuncType, Int32)? {
  let mut imported = 0
  for imp in m.imports {
    if imp.desc is Func(tyidx) {
      if imported == func_idx {
        return m.func_type_at(tyidx).map(ft => (ft, tyidx))
      }
      imported += 1
    }
  }
  let local_idx = func_idx - imported
  if local_idx < 0 || local_idx >= m.funcs.length() {
    return None
  }
  let tyidx = m.funcs[local_idx]
  m.func_type_at(tyidx).map(ft => (ft, tyidx))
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
fn core_tag_type_and_idx_of_tag(
  m : @types.Module,
  tag_idx : Int32,
) -> (@types.FuncType, Int32)? {
  let mut imported = 0
  for imp in m.imports {
    if imp.desc is Tag(type_idx) {
      if imported == tag_idx {
        return m.func_type_at(type_idx).map(ft => (ft, type_idx))
      }
      imported += 1
    }
  }
  let local_idx = tag_idx - imported
  if local_idx < 0 || local_idx >= m.tags.length() {
    return None
  }
  let type_idx = m.tags[local_idx].type_idx
  m.func_type_at(type_idx).map(ft => (ft, type_idx))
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
  let rec_groups = m.type_rec_groups
  match ex.desc {
    Func(func_idx) =>
      match core_func_type_and_idx_of_func(m, func_idx) {
        Some((ft, tyidx)) =>
          Some(Func({ ft, type_idx: Some(tyidx), subtypes, rec_groups, }))
        None => None
      }
    Table(table_idx) =>
      core_table_type_of_idx(m, table_idx).map(fn(tt) {
        Table({ tt, subtypes, rec_groups, })
      })
    Memory(mem_idx) =>
      core_memory_type_of_idx(m, mem_idx).map(fn(mt) { Memory(mt) })
    Global(global_idx) =>
      core_global_type_of_idx(m, global_idx).map(fn(gt) {
        Global({ gt, subtypes, rec_groups, })
      })
    Tag(tag_idx) =>
      core_tag_type_and_idx_of_tag(m, tag_idx).map(pair => {
        Tag({ ft: pair.0, type_idx: Some(pair.1), subtypes, rec_groups, })
      })
  }
}

///|
fn core_import_type_of_module(
  m : @types.Module,
  desc : @types.ImportDesc,
  subtypes : Array[@types.SubType?],
) -> CoreExternType? {
  let rec_groups = m.type_rec_groups
  match desc {
    Func(tyidx) =>
      match m.func_type_at(tyidx) {
        Some(ft) =>
          Some(Func({ ft, type_idx: Some(tyidx), subtypes, rec_groups, }))
        None => None
      }
    Table(tt) => Some(Table({ tt, subtypes, rec_groups, }))
    Memory(mt) => Some(Memory(mt))
    Global(gt) => Some(Global({ gt, subtypes, rec_groups, }))
    Tag(type_idx) =>
      m
      .func_type_at(type_idx)
      .map(ft => Tag({ ft, type_idx: Some(type_idx), subtypes, rec_groups, }))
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
fn CoreTypeReader::read_leb_u64(
  self : CoreTypeReader,
) -> Int64 raise ComponentValidationError {
  let mut result = 0UL
  let mut shift = 0
  while true {
    let byte = self.read_u8()
    if shift == 63 && byte > 1 {
      raise SectionParseError(3, "leb128 too large")
    }
    result = result | ((byte & 0x7f).to_uint64() << shift)
    if (byte & 0x80) == 0 {
      return result.reinterpret_as_int64()
    }
    shift += 7
    if shift > 63 {
      raise SectionParseError(3, "leb128 too large")
    }
  }
  0L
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
  index_map~ : Map[Int32, Int32] = Map([]),
) -> @types.ValueType {
  let map_idx = (i : Int32) => index_map.get(i).unwrap_or(i)
  match vt {
    RefStruct(idx) | RefArray(idx) | RefFuncTyped(idx) | RefContTyped(idx) =>
      concrete_ref_valtype(map_idx(idx), false, subtypes)
    RefNullStruct(idx)
    | RefNullArray(idx)
    | RefNullFuncTyped(idx)
    | RefNullContTyped(idx) =>
      concrete_ref_valtype(map_idx(idx), true, subtypes)
    _ => vt
  }
}

///|
fn fixup_concrete_fieldtype(
  ft : @types.FieldType,
  subtypes : Array[@types.SubType?],
  index_map~ : Map[Int32, Int32] = Map([]),
) -> @types.FieldType {
  match ft.storage_type {
    Val(vt) =>
      {
        storage_type: Val(fixup_concrete_valtype(vt, subtypes, index_map~)),
        mutable: ft.mutable,
      }
    Packed(_) => ft
  }
}

///|
fn fixup_concrete_subtype(
  st : @types.SubType,
  subtypes : Array[@types.SubType?],
  index_map~ : Map[Int32, Int32] = Map([]),
) -> @types.SubType {
  let map_idx = (i : Int32) => index_map.get(i).unwrap_or(i)
  let composite : @types.CompositeType = match st.composite {
    Func(ft) =>
      Func({
        params: ReadOnlyArray::from_array(
          [
            for p in ft.params => {
              fixup_concrete_valtype(p, subtypes, index_map~)
            }
          ],
        ),
        results: ReadOnlyArray::from_array(
          [
            for r in ft.results => {
              fixup_concrete_valtype(r, subtypes, index_map~)
            }
          ],
        ),
      })
    Struct(s) =>
      Struct({
        fields: ReadOnlyArray::from_array(
          [
            for f in s.fields => {
              fixup_concrete_fieldtype(f, subtypes, index_map~)
            }
          ],
        ),
      })
    Array(a) =>
      Array({
        element: fixup_concrete_fieldtype(a.element, subtypes, index_map~),
      })
    Cont(idx) => Cont(map_idx(idx))
  }
  let supertypes = if index_map.is_empty() {
    st.supertypes
  } else {
    ReadOnlyArray::from_array([ for sup in st.supertypes => map_idx(sup) ])
  }
  { final_: st.final_, supertypes, composite, }
}

///|
fn collect_subtype_direct_refs(st : @types.SubType, out : Array[Int32]) -> Unit {
  for sup in st.supertypes {
    out.push(sup)
  }
  fn add_vt(vt : @types.ValueType) -> Unit {
    match vt {
      RefStruct(i)
      | RefNullStruct(i)
      | RefArray(i)
      | RefNullArray(i)
      | RefFuncTyped(i)
      | RefNullFuncTyped(i)
      | RefContTyped(i)
      | RefNullContTyped(i) => out.push(i)
      _ => ()
    }
  }

  match st.composite {
    Func(ft) => {
      for p in ft.params {
        add_vt(p)
      }
      for r in ft.results {
        add_vt(r)
      }
    }
    Struct(s) =>
      for f in s.fields {
        if f.storage_type is Val(vt) {
          add_vt(vt)
        }
      }
    Array(a) => if a.element.storage_type is Val(vt) { add_vt(vt) }
    Cont(i) => out.push(i)
  }
}

///|
/// Interns a foreign `SubType` (and its transitive rec-group closure) into the
/// auxiliary tail of `dst_subtypes` / `dst_rec_groups`, returning the remapped
/// canonical index in `dst_subtypes`.
fn placeholder_core_subtype() -> @types.SubType {
  @types.SubType::func([], [])
}

///|
fn intern_foreign_core_subtype(
  src_idx : Int32,
  src_subtypes : Array[@types.SubType?],
  src_rec_groups : Array[Int32],
  dst_subtypes : Array[@types.SubType?],
  dst_dense_subtypes : Array[@types.SubType],
  dst_rec_groups : Array[Int32],
  next_rec_id : Ref[Int32],
  visiting_map : Map[Int32, Int32],
) -> Int32 {
  let dummy = placeholder_core_subtype()
  if visiting_map.get(src_idx) is Some(mapped) {
    return mapped
  }
  if src_idx < 0 || src_idx >= src_subtypes.length() {
    let idx = dst_subtypes.length()
    let gid = next_rec_id.val
    next_rec_id.val += 1
    dst_subtypes.push(None)
    dst_dense_subtypes.push(dummy)
    dst_rec_groups.push(gid)
    visiting_map.set(src_idx, idx)
    return idx
  }
  let group_members : Array[Int32] = []
  if src_idx < src_rec_groups.length() {
    let gid = src_rec_groups[src_idx]
    let mut lo = src_idx
    while lo > 0 && src_rec_groups[lo - 1] == gid {
      lo -= 1
    }
    let mut hi = src_idx
    let max_idx = if src_subtypes.length() < src_rec_groups.length() {
      src_subtypes.length()
    } else {
      src_rec_groups.length()
    }
    while hi + 1 < max_idx && src_rec_groups[hi + 1] == gid {
      hi += 1
    }
    for k in lo..<=hi {
      group_members.push(k)
    }
  } else {
    group_members.push(src_idx)
  }
  let new_gid = next_rec_id.val
  next_rec_id.val += 1
  let dst_group_indices : Array[Int32] = []
  for member_idx in group_members {
    let dst_idx = dst_subtypes.length()
    let entry = src_subtypes[member_idx]
    dst_subtypes.push(entry)
    dst_dense_subtypes.push(entry.unwrap_or(dummy))
    dst_rec_groups.push(new_gid)
    visiting_map.set(member_idx, dst_idx)
    dst_group_indices.push(dst_idx)
  }
  // Recursively intern all referenced indices outside this group, then fix up.
  for member_idx in group_members {
    if src_subtypes[member_idx] is Some(st) {
      let refs : Array[Int32] = []
      collect_subtype_direct_refs(st, refs)
      for r_idx in refs {
        if visiting_map.get(r_idx) is None {
          ignore(
            intern_foreign_core_subtype(
              r_idx, src_subtypes, src_rec_groups, dst_subtypes, dst_dense_subtypes,
              dst_rec_groups, next_rec_id, visiting_map,
            ),
          )
        }
      }
    }
  }
  for k, member_idx in group_members {
    let dst_idx = dst_group_indices[k]
    if src_subtypes[member_idx] is Some(st) {
      let fixed = fixup_concrete_subtype(
        st,
        dst_subtypes,
        index_map=visiting_map,
      )
      dst_subtypes[dst_idx] = Some(fixed)
      dst_dense_subtypes[dst_idx] = fixed
    }
  }
  visiting_map.get(src_idx).unwrap_or(0)
}

///|
fn validate_parsed_core_subtypes(
  start_idx : Int32,
  end_idx : Int32,
  subtypes : Array[@types.SubType?],
  dense_subtypes : Array[@types.SubType],
  rec_groups : Array[Int32],
  module_mask : Array[Bool],
) -> Unit raise ComponentValidationError {
  let mut ctx_opt : @types.SubtypingContext? = None
  for idx in start_idx..<end_idx {
    guard subtypes.get(idx).bind(v => v) is Some(st) else { continue }
    if st.composite is Cont(target) {
      if (target < module_mask.length() && module_mask[target]) ||
        !(subtypes.get(target).bind(v => v) is Some({ composite: Func(_), .. })) {
        raise SectionParseError(
          3, "continuation target must be a function type",
        )
      }
    }
    let mut depth = 0
    let mut cur_opt : Int32? = st.supertypes.get(0)
    while cur_opt is Some(sup_idx) {
      depth += 1
      if depth > 63 {
        raise SectionParseError(3, "sub typing depth exceeds maximum of 63")
      }
      cur_opt = subtypes
        .get(sup_idx)
        .bind(v => v)
        .bind(sup_st => sup_st.supertypes.get(0))
    }
    if !st.supertypes.is_empty() {
      let ctx = match ctx_opt {
        Some(c) => c
        None => {
          let c = @types.SubtypingContext::same_module(
            dense_subtypes[:],
            rec_groups=rec_groups[:],
          )
          ctx_opt = Some(c)
          c
        }
      }
      for sup in st.supertypes {
        if !ctx.validate_declared_subtype(idx, sup) {
          raise SectionParseError(3, "sub type must match super type")
        }
      }
    }
  }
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
  local_rec_groups : Array[Int32],
  visible_bound : Int32,
  canonical_idx_map : Map[Int32, Int32],
) -> CoreExternType? raise ComponentValidationError {
  let empty_mask : Array[Bool] = []
  match kind {
    0x00 => {
      let idx = self.read_leb_u32()
      if idx < 0 || idx >= visible_bound {
        raise SectionParseError(3, "type index out of bounds")
      }
      let canon_idx = canonical_idx_map.get(idx).unwrap_or(idx)
      match local_subtypes.get(canon_idx).bind(v => v) {
        Some(st) =>
          match st.composite {
            Func(ft) =>
              Some(
                Func({
                  ft,
                  type_idx: Some(canon_idx),
                  subtypes: local_subtypes,
                  rec_groups: local_rec_groups,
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
      let raw_elem_ty = self.read_core_valtype(
        local_subtypes, empty_mask, visible_bound, true,
      )
      let elem_ty = fixup_concrete_valtype(
        raw_elem_ty,
        local_subtypes,
        index_map=canonical_idx_map,
      )
      let flags = self.read_u8()
      if (flags & 0xfa) != 0 {
        raise SectionParseError(3, "invalid table limits flags")
      }
      let is_table64 = (flags & 0x04) != 0
      let min = if is_table64 {
        self.read_leb_u64()
      } else {
        self.read_leb_u32().reinterpret_as_uint().to_int64()
      }
      let max = if (flags & 0x01) != 0 {
        let m = if is_table64 {
          self.read_leb_u64()
        } else {
          self.read_leb_u32().reinterpret_as_uint().to_int64()
        }
        if m.reinterpret_as_uint64() < min.reinterpret_as_uint64() {
          raise SectionParseError(
            3, "table size minimum must not be greater than maximum",
          )
        }
        Some(m)
      } else {
        None
      }
      let limits : @types.Limits = { min, max, }
      Some(
        Table({
          tt: { elem_type: elem_ty, limits, is_table64, },
          subtypes: local_subtypes,
          rec_groups: local_rec_groups,
        }),
      )
    }
    0x02 => {
      let flags = self.read_u8()
      if (flags & 0xf0) != 0 {
        raise SectionParseError(3, "invalid memory limits flags")
      }
      let is_shared = (flags & 0x02) != 0
      let has_max = (flags & 0x01) != 0
      if is_shared && !has_max {
        raise SectionParseError(3, "shared memory must have a maximum size")
      }
      let is_memory64 = (flags & 0x04) != 0
      let min = if is_memory64 {
        self.read_leb_u64()
      } else {
        self.read_leb_u32().reinterpret_as_uint().to_int64()
      }
      let max = if has_max {
        Some(
          if is_memory64 {
            self.read_leb_u64()
          } else {
            self.read_leb_u32().reinterpret_as_uint().to_int64()
          },
        )
      } else {
        None
      }
      let page_size_log2 = if (flags & 0x08) != 0 {
        let ps = self.read_leb_u32()
        if ps != 0 && ps != 16 {
          raise SectionParseError(3, "invalid custom page size")
        }
        ps
      } else {
        16
      }
      let max_pages : UInt64 = if is_memory64 {
        if page_size_log2 == 0 {
          0xFFFF_FFFF_FFFF_FFFFUL
        } else {
          1UL << (64 - page_size_log2)
        }
      } else {
        1UL << (32 - page_size_log2)
      }
      if min.reinterpret_as_uint64() > max_pages {
        raise SectionParseError(3, "memory size out of bounds")
      }
      if max is Some(maxv) &&
        (
          maxv.reinterpret_as_uint64() > max_pages ||
          maxv.reinterpret_as_uint64() < min.reinterpret_as_uint64()
        ) {
        raise SectionParseError(3, "memory size out of bounds")
      }
      let limits : @types.Limits = { min, max, }
      Some(Memory({ limits, is_memory64, is_shared, page_size_log2, }))
    }
    0x03 => {
      let raw_vt = self.read_core_valtype(
        local_subtypes, empty_mask, visible_bound, true,
      )
      let vt = fixup_concrete_valtype(
        raw_vt,
        local_subtypes,
        index_map=canonical_idx_map,
      )
      let mut_byte = self.read_u8()
      if mut_byte != 0x00 && mut_byte != 0x01 {
        raise SectionParseError(3, "invalid global mutability")
      }
      Some(
        Global({
          gt: { value_type: vt, mutable: mut_byte != 0, },
          subtypes: local_subtypes,
          rec_groups: local_rec_groups,
        }),
      )
    }
    0x04 => {
      if self.read_u8() != 0 {
        raise SectionParseError(3, "invalid tag attribute")
      }
      let idx = self.read_leb_u32()
      if idx < 0 || idx >= visible_bound {
        raise SectionParseError(3, "type index out of bounds")
      }
      let canon_idx = canonical_idx_map.get(idx).unwrap_or(idx)
      match local_subtypes.get(canon_idx).bind(v => v) {
        Some(st) =>
          match st.composite {
            Func(ft) =>
              Some(
                Tag({
                  ft,
                  type_idx: Some(canon_idx),
                  subtypes: local_subtypes,
                  rec_groups: local_rec_groups,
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
  Sub(@types.SubType, Int32, Array[@types.SubType?], Array[Int32])
}

///|
fn resolve_aliased_core_subtype(
  depth : Int32,
  idx : Int32,
  visible_bound : Int32,
  local_subtypes : Array[@types.SubType?],
  local_rec_groups : Array[Int32],
  canonical_idx_map : Map[Int32, Int32],
  current_core_types : Array[CoreTypeEntry?],
  outer_core_types : Array[Array[CoreTypeEntry?]],
  check_outer_bounds~ : Bool,
) -> (Int32, Array[@types.SubType?], Array[Int32])? raise ComponentValidationError {
  if depth == 0 {
    if check_outer_bounds && (idx < 0 || idx >= visible_bound) {
      raise SectionParseError(3, "type index out of bounds")
    }
    let canon = canonical_idx_map.get(idx).unwrap_or(idx)
    return Some((canon, local_subtypes, local_rec_groups))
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
        Some(Sub(_, src_idx, src_subtypes, src_rec_groups)) =>
          Some((src_idx, src_subtypes, src_rec_groups))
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
  // First store visible slots in `visible_slots`; any auxiliary interned
  // closures from outer aliases are appended after all declarations, or
  // dynamically via `aux_subtypes`! Wait: since `read_module_type` reads types
  // and imports/exports interleaved, if we keep `local_subtypes` where indices
  // `0..<visible_count` are visible, and if an outer alias appends auxiliary
  // types right away, `local_subtypes.length()` would exceed `visible_count`!
  // Instead, store auxiliary closures in `local_subtypes` ONLY when finalizing,
  // OR even simpler: map visible slot `v_idx` -> `slot_idx_in_pool[v_idx]`!
  let dummy = placeholder_core_subtype()
  let pool_subtypes : Array[@types.SubType?] = []
  let pool_dense_subtypes : Array[@types.SubType] = []
  let pool_rec_groups : Array[Int32] = []
  let visible_subtypes : Array[@types.SubType?] = []
  let visible_to_pool : Array[Int32] = []
  let canonical_idx_map : Map[Int32, Int32] = Map([])
  let next_rec_id : Ref[Int32] = Ref(1)
  let foreign_memos : Array[(Array[@types.SubType?], Map[Int32, Int32])] = []
  let empty_mask : Array[Bool] = []
  let mut detail_error = None
  let max_outer_depth = outer_core_types.length() + 1

  fn foreign_memo_for(
    src_subtypes : Array[@types.SubType?],
  ) -> Map[Int32, Int32] {
    for pair in foreign_memos {
      if physical_equal(pair.0, src_subtypes) {
        return pair.1
      }
    }
    let memo : Map[Int32, Int32] = Map([])
    foreign_memos.push((src_subtypes, memo))
    memo
  }

  fn read_extern(
    kind : Int32,
  ) -> CoreExternType? raise ComponentValidationError {
    let ty = r.read_extern_type_sig(
      kind,
      pool_subtypes,
      pool_rec_groups,
      visible_to_pool.length(),
      canonical_idx_map,
    )
    let detail = match ty {
      Some(Table(table)) =>
        match table.tt.elem_type {
          I32 | I64 | F32 | F64 | V128 =>
            Some(SectionParseError(3, "table element type must be a reference"))
          _ => None
        }
      Some(Tag(fe)) if !fe.ft.results.is_empty() =>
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
          let vis_start = visible_to_pool.length()
          let vis_bound = vis_start + rec_len
          let pool_start = pool_subtypes.length()
          let gid = next_rec_id.val
          next_rec_id.val += 1
          for j in 0..<rec_len {
            let p_idx = pool_start + j
            pool_subtypes.push(None)
            pool_dense_subtypes.push(dummy)
            pool_rec_groups.push(gid)
            visible_subtypes.push(None)
            visible_to_pool.push(p_idx)
            canonical_idx_map.set(vis_start + j, p_idx)
          }
          for j in 0..<rec_len {
            let st = r.read_core_subtype_after_op(
              r.read_u8(),
              visible_subtypes,
              empty_mask,
              vis_start + j,
              vis_bound,
              true,
            )
            visible_subtypes[vis_start + j] = Some(st)
            pool_subtypes[pool_start + j] = Some(st)
            pool_dense_subtypes[pool_start + j] = st
          }
          for j in 0..<rec_len {
            if pool_subtypes[pool_start + j] is Some(st) {
              let fixed = fixup_concrete_subtype(
                st,
                pool_subtypes,
                index_map=canonical_idx_map,
              )
              pool_subtypes[pool_start + j] = Some(fixed)
              pool_dense_subtypes[pool_start + j] = fixed
              visible_subtypes[vis_start + j] = Some(fixed)
            }
          }
          validate_parsed_core_subtypes(
            pool_start,
            pool_start + rec_len,
            pool_subtypes,
            pool_dense_subtypes,
            pool_rec_groups,
            [],
          )
        } else {
          let vis_idx = visible_to_pool.length()
          let p_idx = pool_subtypes.length()
          let gid = next_rec_id.val
          next_rec_id.val += 1
          pool_subtypes.push(None)
          pool_dense_subtypes.push(dummy)
          pool_rec_groups.push(gid)
          visible_subtypes.push(None)
          visible_to_pool.push(p_idx)
          canonical_idx_map.set(vis_idx, p_idx)
          let st = r.read_core_subtype_after_op(
            op,
            visible_subtypes,
            empty_mask,
            vis_idx,
            vis_idx + 1,
            true,
          )
          let fixed = fixup_concrete_subtype(
            st,
            pool_subtypes,
            index_map=canonical_idx_map,
          )
          pool_subtypes[p_idx] = Some(fixed)
          pool_dense_subtypes[p_idx] = fixed
          visible_subtypes[vis_idx] = Some(fixed)
          validate_parsed_core_subtypes(
            p_idx,
            p_idx + 1,
            pool_subtypes,
            pool_dense_subtypes,
            pool_rec_groups,
            [],
          )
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
            if sort == 0x10 || sort == 0x05 {
              let vis_idx = visible_to_pool.length()
              if depth == 0 {
                if check_outer_bounds &&
                  (idx < 0 || idx >= visible_to_pool.length()) {
                  raise SectionParseError(3, "type index out of bounds")
                }
                let p_idx = canonical_idx_map.get(idx).unwrap_or(0)
                visible_subtypes.push(pool_subtypes.get(p_idx).bind(v => v))
                visible_to_pool.push(p_idx)
                canonical_idx_map.set(vis_idx, p_idx)
              } else {
                let resolved = resolve_aliased_core_subtype(
                  depth,
                  idx,
                  visible_to_pool.length(),
                  pool_subtypes,
                  pool_rec_groups,
                  canonical_idx_map,
                  current_core_types,
                  outer_core_types,
                  check_outer_bounds~,
                )
                let p_idx = match resolved {
                  Some((src_idx, src_subtypes, src_rec_groups)) =>
                    intern_foreign_core_subtype(
                      src_idx,
                      src_subtypes,
                      src_rec_groups,
                      pool_subtypes,
                      pool_dense_subtypes,
                      pool_rec_groups,
                      next_rec_id,
                      foreign_memo_for(src_subtypes),
                    )
                  None => {
                    let ph = pool_subtypes.length()
                    let gid = next_rec_id.val
                    next_rec_id.val += 1
                    pool_subtypes.push(None)
                    pool_dense_subtypes.push(dummy)
                    pool_rec_groups.push(gid)
                    ph
                  }
                }
                visible_subtypes.push(pool_subtypes.get(p_idx).bind(v => v))
                visible_to_pool.push(p_idx)
                canonical_idx_map.set(vis_idx, p_idx)
              }
            } else {
              raise SectionParseError(3, "invalid module type alias sort")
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
/// Per-scope shared storage for core subtypes and recursion groups so N
/// declarations in the same scope validate in O(N) total time and space.
priv struct CoreSubtypePool {
  subtypes : Array[@types.SubType?]
  dense_subtypes : Array[@types.SubType]
  rec_groups : Array[Int32]
  visible_subtypes : Array[@types.SubType?]
  module_mask : Array[Bool]
  canonical_idx_map : Map[Int32, Int32]
  next_rec_id : Ref[Int32]
  foreign_memos : Array[(Array[@types.SubType?], Map[Int32, Int32])]
  mut synced_count : Int32
}

///|
fn CoreSubtypePool::new() -> CoreSubtypePool {
  {
    subtypes: [],
    dense_subtypes: [],
    rec_groups: [],
    visible_subtypes: [],
    module_mask: [],
    canonical_idx_map: Map([]),
    next_rec_id: Ref(1),
    foreign_memos: [],
    synced_count: 0,
  }
}

///|
fn CoreSubtypePool::foreign_memo_for(
  self : CoreSubtypePool,
  src_subtypes : Array[@types.SubType?],
) -> Map[Int32, Int32] {
  for pair in self.foreign_memos {
    if physical_equal(pair.0, src_subtypes) {
      return pair.1
    }
  }
  let memo : Map[Int32, Int32] = Map([])
  self.foreign_memos.push((src_subtypes, memo))
  memo
}

///|
fn CoreSubtypePool::sync_with(
  self : CoreSubtypePool,
  current_core_types : Array[CoreTypeEntry?],
) -> Unit {
  let dummy = placeholder_core_subtype()
  while self.synced_count < current_core_types.length() {
    let vis_idx = self.synced_count
    match current_core_types[vis_idx] {
      Some(Sub(st, src_idx, src_subtypes, src_rec_groups)) => {
        let p_idx = if physical_equal(src_subtypes, self.subtypes) {
          src_idx
        } else {
          intern_foreign_core_subtype(
            src_idx,
            src_subtypes,
            src_rec_groups,
            self.subtypes,
            self.dense_subtypes,
            self.rec_groups,
            self.next_rec_id,
            self.foreign_memo_for(src_subtypes),
          )
        }
        self.visible_subtypes.push(
          Some(self.subtypes.get(p_idx).bind(v => v).unwrap_or(st)),
        )
        self.module_mask.push(false)
        self.canonical_idx_map.set(vis_idx, p_idx)
      }
      Some(Module(_)) => {
        self.visible_subtypes.push(None)
        self.module_mask.push(true)
      }
      None => {
        let p_idx = self.subtypes.length()
        let gid = self.next_rec_id.val
        self.next_rec_id.val += 1
        self.subtypes.push(None)
        self.dense_subtypes.push(dummy)
        self.rec_groups.push(gid)
        self.visible_subtypes.push(None)
        self.module_mask.push(false)
        self.canonical_idx_map.set(vis_idx, p_idx)
      }
    }
    self.synced_count += 1
  }
}

///|
fn CoreTypeReader::read_component_core_type_group(
  r : CoreTypeReader,
  current_core_types : Array[CoreTypeEntry?],
  outer_core_types : Array[Array[CoreTypeEntry?]],
  pool : CoreSubtypePool,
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
  pool.sync_with(current_core_types)
  let dummy = placeholder_core_subtype()
  let pool_subtypes = pool.subtypes
  let pool_dense_subtypes = pool.dense_subtypes
  let pool_rec_groups = pool.rec_groups
  let visible_subtypes = pool.visible_subtypes
  let module_mask = pool.module_mask
  let canonical_idx_map = pool.canonical_idx_map
  let next_rec_id = pool.next_rec_id
  let vis_start = visible_subtypes.length()
  let saved_pool_len = pool_subtypes.length()
  let saved_rec_id = next_rec_id.val
  let mut added_vis = 0
  errdefer {
    pool_subtypes.truncate(saved_pool_len)
    pool_dense_subtypes.truncate(saved_pool_len)
    pool_rec_groups.truncate(saved_pool_len)
    visible_subtypes.truncate(vis_start)
    module_mask.truncate(vis_start)
    for j in 0..<added_vis {
      ignore(canonical_idx_map.remove(vis_start + j))
    }
    next_rec_id.val = saved_rec_id
  }
  if op == 0x4e {
    let rec_len = r.read_leb_u32()
    let vis_bound = vis_start + rec_len
    let pool_start = pool_subtypes.length()
    let gid = next_rec_id.val
    next_rec_id.val += 1
    for j in 0..<rec_len {
      visible_subtypes.push(None)
      module_mask.push(false)
      pool_subtypes.push(None)
      pool_dense_subtypes.push(dummy)
      pool_rec_groups.push(gid)
      canonical_idx_map.set(vis_start + j, pool_start + j)
      added_vis += 1
    }
    for j in 0..<rec_len {
      let st = r.read_core_subtype_after_op(
        r.read_u8(),
        visible_subtypes,
        module_mask,
        vis_start + j,
        vis_bound,
        check_outer_bounds,
      )
      visible_subtypes[vis_start + j] = Some(st)
      pool_subtypes[pool_start + j] = Some(st)
      pool_dense_subtypes[pool_start + j] = st
    }
    let out : Array[CoreTypeEntry] = []
    for j in 0..<rec_len {
      let p_idx = pool_start + j
      if pool_subtypes[p_idx] is Some(st) {
        let fixed = fixup_concrete_subtype(
          st,
          pool_subtypes,
          index_map=canonical_idx_map,
        )
        pool_subtypes[p_idx] = Some(fixed)
        pool_dense_subtypes[p_idx] = fixed
        out.push(Sub(fixed, p_idx, pool_subtypes, pool_rec_groups))
      }
    }
    if check_outer_bounds {
      validate_parsed_core_subtypes(
        pool_start,
        pool_start + rec_len,
        pool_subtypes,
        pool_dense_subtypes,
        pool_rec_groups,
        [],
      )
    }
    visible_subtypes.truncate(vis_start)
    module_mask.truncate(vis_start)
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
  let p_idx = pool_subtypes.length()
  let gid = next_rec_id.val
  next_rec_id.val += 1
  visible_subtypes.push(None)
  module_mask.push(false)
  pool_subtypes.push(None)
  pool_dense_subtypes.push(dummy)
  pool_rec_groups.push(gid)
  canonical_idx_map.set(vis_start, p_idx)
  added_vis = 1
  let st = r.read_core_subtype_after_op(
    sub_op,
    visible_subtypes,
    module_mask,
    vis_start,
    vis_start + 1,
    check_outer_bounds,
  )
  let fixed = fixup_concrete_subtype(
    st,
    pool_subtypes,
    index_map=canonical_idx_map,
  )
  pool_subtypes[p_idx] = Some(fixed)
  pool_dense_subtypes[p_idx] = fixed
  if check_outer_bounds {
    validate_parsed_core_subtypes(
      p_idx,
      p_idx + 1,
      pool_subtypes,
      pool_dense_subtypes,
      pool_rec_groups,
      [],
    )
  }
  visible_subtypes.truncate(vis_start)
  module_mask.truncate(vis_start)
  [Sub(fixed, p_idx, pool_subtypes, pool_rec_groups)]
}

///|
fn parse_core_type_section(
  payload : Bytes,
  target_core_types : Array[CoreTypeEntry?],
  outer_core_types : Array[Array[CoreTypeEntry?]],
  pool : CoreSubtypePool,
) -> Int32 raise ComponentValidationError {
  let r = CoreTypeReader::CoreTypeReader(payload)
  let n = r.read_leb_u32()
  pool.sync_with(target_core_types)
  let saved_core_len = target_core_types.length()
  let saved_synced = pool.synced_count
  let saved_pool_len = pool.subtypes.length()
  let saved_vis_len = pool.visible_subtypes.length()
  let saved_rec_id = pool.next_rec_id.val
  errdefer {
    target_core_types.truncate(saved_core_len)
    pool.subtypes.truncate(saved_pool_len)
    pool.dense_subtypes.truncate(saved_pool_len)
    pool.rec_groups.truncate(saved_pool_len)
    pool.visible_subtypes.truncate(saved_vis_len)
    pool.module_mask.truncate(saved_vis_len)
    for vis_i in saved_synced..<pool.synced_count {
      ignore(pool.canonical_idx_map.remove(vis_i))
    }
    pool.synced_count = saved_synced
    pool.next_rec_id.val = saved_rec_id
  }
  for _ in 0..<n {
    let group = r.read_component_core_type_group(
      target_core_types,
      outer_core_types,
      pool,
      allow_prefixed=true,
      check_outer_bounds=true,
    )
    for item in group {
      target_core_types.push(Some(item))
    }
  }
  if !r.is_eof() {
    raise SectionParseError(3, "trailing bytes in core type section")
  }
  // Preserve structural-before-detail error ordering across the section.
  for i in saved_core_len..<target_core_types.length() {
    if target_core_types[i] is Some(Module(sig)) &&
      sig.detail_error is Some(error) {
      raise error
    }
  }
  target_core_types.length() - saved_core_len
}

///|
fn parse_single_component_core_type(
  payload : Bytes,
  current_core_types : Array[CoreTypeEntry?],
  outer_core_types : Array[Array[CoreTypeEntry?]],
  pool : CoreSubtypePool,
  allow_prefixed~ : Bool,
  check_outer_bounds~ : Bool,
  raise_detail_error~ : Bool,
) -> Array[CoreTypeEntry] raise ComponentValidationError {
  let r = CoreTypeReader::CoreTypeReader(payload)
  let group = r.read_component_core_type_group(
    current_core_types,
    outer_core_types,
    pool,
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
