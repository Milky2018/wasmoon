///|
/// Scoped index spaces and validation state for a single concrete component.

///|
priv struct Counts {
  mut func : Int32
  mut value : Int32
  mut component : Int32
  mut instance : Int32
  mut core_func : Int32
  mut core_module : Int32
  mut core_instance : Int32
  mut core_type : Int32
  mut core_table : Int32
  mut core_memory : Int32
  mut core_global : Int32
  mut core_tag : Int32
}

///|
fn Counts::Counts() -> Counts {
  {
    func: 0,
    value: 0,
    component: 0,
    instance: 0,
    core_func: 0,
    core_module: 0,
    core_instance: 0,
    core_type: 0,
    core_table: 0,
    core_memory: 0,
    core_global: 0,
    core_tag: 0,
  }
}

///|
priv struct InstanceSig {
  exports : Map[String, @component.Sort]
  nested : Map[String, InstanceSig]
}

///|
fn InstanceSig::InstanceSig() -> InstanceSig {
  { exports: Map([]), nested: Map([]), }
}

///|
priv struct CoreInstanceIndexEntry {
  export_kinds : Map[String, Int32]?
  export_types : Map[String, CoreExternType]?
}

///|
fn CoreInstanceIndexEntry::unknown() -> CoreInstanceIndexEntry {
  { export_kinds: None, export_types: None, }
}

///|
priv struct CoreModuleIndexEntry {
  definition : @types.Module?
  export_kinds : Map[String, Int32]?
  export_types : Map[String, CoreExternType]?
  import_types : Array[CoreModuleTypeImport]?
}

///|
fn CoreModuleIndexEntry::unknown() -> CoreModuleIndexEntry {
  {
    definition: None,
    export_kinds: None,
    export_types: None,
    import_types: None,
  }
}

///|
priv struct InstanceIndexEntry {
  signature : InstanceSig?
  size : Int32
  type_indices : Array[Int32]?
  function_indices : Array[Int32]?
  exported_types : Map[String, ExportedTypeInfo]?
  type_signatures : Map[String, TypeSig]?
  function_signatures : Map[String, FuncSigShape]?
  value_signatures : Map[String, TypeSig]?
  value_eq_ids : Map[String, Int32]?
  exported_components : Map[String, ComponentIndexEntry]?
  exported_core_modules : Map[String, CoreModuleIndexEntry]?
  nested_type_signatures : Map[String, Map[String, TypeSig]]?
  nested_function_signatures : Map[String, Map[String, FuncSigShape]]?
  nested_instances : Map[String, InstanceIndexEntry]?
  in_interface : Bool
}

///|
fn InstanceIndexEntry::unknown() -> InstanceIndexEntry {
  {
    signature: None,
    size: 1,
    type_indices: None,
    function_indices: None,
    exported_types: None,
    type_signatures: None,
    function_signatures: None,
    value_signatures: None,
    value_eq_ids: None,
    exported_components: None,
    exported_core_modules: None,
    nested_type_signatures: None,
    nested_function_signatures: None,
    nested_instances: None,
    in_interface: false,
  }
}

///|
priv struct ComponentIndexEntry {
  size : Int32
  import_sorts : Map[String, @component.Sort]?
  import_instance_sigs : Map[String, InstanceSig]?
  import_instances : Map[String, InstanceIndexEntry]?
  import_components : Map[String, ComponentIndexEntry]?
  import_func_sigs : Map[String, FuncSigShape]?
  import_value_sigs : Map[String, TypeSig]?
  import_value_eq_groups : Map[String, Int32]?
  import_instance_resource_exports : Map[String, Map[String, Int32]]?
  import_type_bounds : Map[String, @component.TypeBound]?
  import_type_sigs : Map[String, TypeSig]?
  import_core_modules : Map[String, CoreModuleRequirement]?
  export_sorts : Map[String, @component.Sort]?
  export_instance_sigs : Map[String, InstanceSig]?
  export_instance_type_sigs : Map[String, Map[String, TypeSig]]?
  export_instance_func_sigs : Map[String, Map[String, FuncSigShape]]?
  export_instances : Map[String, InstanceIndexEntry]?
  export_components : Map[String, ComponentIndexEntry]?
  export_core_modules : Map[String, CoreModuleIndexEntry]?
  export_type_sigs : Map[String, TypeSig]?
  export_subresources : Map[String, Bool]?
  export_func_sigs : Map[String, FuncSigShape]?
  export_value_sigs : Map[String, TypeSig]?
  export_value_eq_groups : Map[String, Int32]?
}

///|
fn ComponentIndexEntry::unknown(size : Int32) -> ComponentIndexEntry {
  {
    size,
    import_sorts: None,
    import_instance_sigs: None,
    import_instances: None,
    import_components: None,
    import_func_sigs: None,
    import_value_sigs: None,
    import_value_eq_groups: None,
    import_instance_resource_exports: None,
    import_core_modules: None,
    import_type_bounds: None,
    import_type_sigs: None,
    export_sorts: None,
    export_instance_sigs: None,
    export_instance_type_sigs: None,
    export_instance_func_sigs: None,
    export_instances: None,
    export_components: None,
    export_core_modules: None,
    export_type_sigs: None,
    export_subresources: None,
    export_func_sigs: None,
    export_value_sigs: None,
    export_value_eq_groups: None,
  }
}

///|
priv struct ComponentSignatureBuilder {
  import_sorts : Map[String, @component.Sort]
  import_core_modules : Map[String, CoreModuleRequirement]
  import_instance_sigs : Map[String, InstanceSig]
  import_instances : Map[String, InstanceIndexEntry]
  import_components : Map[String, ComponentIndexEntry]
  import_func_sigs : Map[String, FuncSigShape]
  import_value_sigs : Map[String, TypeSig]
  import_value_eq_groups : Map[String, Int32]
  import_instance_resource_exports : Map[String, Map[String, Int32]]
  import_type_bounds : Map[String, @component.TypeBound]
  import_type_sigs : Map[String, TypeSig]
  export_sorts : Map[String, @component.Sort]
  export_instance_sigs : Map[String, InstanceSig]
  export_instance_type_sigs : Map[String, Map[String, TypeSig]]
  export_instance_func_sigs : Map[String, Map[String, FuncSigShape]]
  export_instances : Map[String, InstanceIndexEntry]
  export_components : Map[String, ComponentIndexEntry]
  export_core_modules : Map[String, CoreModuleIndexEntry]
  export_type_sigs : Map[String, TypeSig]
  export_subresources : Map[String, Bool]
  export_func_sigs : Map[String, FuncSigShape]
  export_value_sigs : Map[String, TypeSig]
  export_value_eq_groups : Map[String, Int32]
}

///|
fn ComponentSignatureBuilder::new() -> ComponentSignatureBuilder {
  {
    import_sorts: Map([]),
    import_core_modules: Map([]),
    import_instance_sigs: Map([]),
    import_instances: Map([]),
    import_components: Map([]),
    import_func_sigs: Map([]),
    import_value_sigs: Map([]),
    import_value_eq_groups: Map([]),
    import_instance_resource_exports: Map([]),
    import_type_bounds: Map([]),
    import_type_sigs: Map([]),
    export_sorts: Map([]),
    export_instance_sigs: Map([]),
    export_instance_type_sigs: Map([]),
    export_instance_func_sigs: Map([]),
    export_instances: Map([]),
    export_components: Map([]),
    export_core_modules: Map([]),
    export_type_sigs: Map([]),
    export_subresources: Map([]),
    export_func_sigs: Map([]),
    export_value_sigs: Map([]),
    export_value_eq_groups: Map([]),
  }
}

///|
priv struct ComponentScope {
  is_root : Bool
  cfg : ComponentValidationConfig
  depth : Int32
  counts : Counts
  type_table : Array[@component.TypeDef?]
  slot_arena : SlotArena
  slot_scope_id : Int32
  outer_slot_frame_ids : Array[Int32]
  known_type_sigs : Map[Int32, TypeSig]
  local_resource_types : Array[Bool]
  resource_ids : Array[Int32?]
  next_resource_id : Ref[Int32]
  type_sizes : Array[Int32]
  type_depths : Array[Int32]
  components : Array[ComponentIndexEntry]
  mut export_size : Int32
  named_types : Map[Int32, Int32]
  import_named_types : Map[Int32, Int32]
  core_types : Array[CoreModuleTypeSignature?]
  core_type_bounds : Array[Int32]
  core_modules : Array[CoreModuleIndexEntry]
  core_func_types : Array[@types.FuncType?]
  core_instances : Array[CoreInstanceIndexEntry]
  core_memory_types : Array[@types.MemoryType?]
  instances : Array[InstanceIndexEntry]
  func_types : Array[@component.FuncType?]
  func_sig_shapes : Array[FuncSigShape?]
  mut imported_funcs : Int32
  value_types : Array[TypeSig?]
  value_eq_groups : Array[Int32]
  mut next_value_eq_id : Int32
  instance_export_value_eq_ids : Map[(Int32, String), Int32]
  used_values : Map[Int32, Bool]
  seen_import_names : Map[String, String]
  seen_export_names : Map[String, String]
  import_resource_names : Map[String, Int32]
  export_resource_names : Map[String, Int32]
  type_outers : Array[Array[@component.TypeDef?]]
  resource_id_outers : Array[Array[Int32?]]
  type_outer_depths : Array[Int32]
  core_type_outers : Array[Array[CoreModuleTypeSignature?]]
  component_outers : Array[Array[ComponentIndexEntry]]
  sig : ComponentSignatureBuilder
}

///|
fn ComponentScope::root(cfg : ComponentValidationConfig) -> ComponentScope {
  ComponentScope::with_outers(
    true,
    cfg,
    0,
    Ref(0),
    SlotArena::new(),
    [],
    [],
    [],
    [],
    [],
    [],
  )
}

///|
fn ComponentScope::with_outers(
  is_root : Bool,
  cfg : ComponentValidationConfig,
  depth : Int32,
  next_resource_id : Ref[Int32],
  slot_arena : SlotArena,
  outer_slot_frame_ids : Array[Int32],
  type_outers : Array[Array[@component.TypeDef?]],
  resource_id_outers : Array[Array[Int32?]],
  type_outer_depths : Array[Int32],
  core_type_outers : Array[Array[CoreModuleTypeSignature?]],
  component_outers : Array[Array[ComponentIndexEntry]],
) -> ComponentScope {
  let slot_scope_id = slot_arena.alloc_scope()
  {
    is_root,
    cfg,
    depth,
    counts: Counts(),
    type_table: [],
    slot_arena,
    slot_scope_id,
    outer_slot_frame_ids,
    known_type_sigs: Map([]),
    local_resource_types: [],
    resource_ids: [],
    next_resource_id,
    type_sizes: [],
    type_depths: [],
    components: [],
    export_size: 1,
    named_types: Map([]),
    import_named_types: Map([]),
    core_types: [],
    core_type_bounds: core_type_outers.map(scope => scope.length()),
    core_modules: [],
    core_func_types: [],
    core_instances: [],
    core_memory_types: [],
    instances: [],
    func_types: [],
    func_sig_shapes: [],
    imported_funcs: 0,
    value_types: [],
    value_eq_groups: [],
    next_value_eq_id: 0,
    instance_export_value_eq_ids: Map([]),
    used_values: Map([]),
    seen_import_names: Map([]),
    seen_export_names: Map([]),
    import_resource_names: Map([]),
    export_resource_names: Map([]),
    type_outers,
    resource_id_outers,
    type_outer_depths,
    core_type_outers,
    component_outers,
    sig: ComponentSignatureBuilder::new(),
  }
}

///|
fn ComponentScope::nested_scope(self : ComponentScope) -> ComponentScope {
  ComponentScope::with_outers(
    false,
    self.cfg,
    self.depth + 1,
    self.next_resource_id,
    self.slot_arena,
    [self.slot_scope_id, ..self.outer_slot_frame_ids],
    [self.type_table] + self.type_outers,
    [self.resource_ids] + self.resource_id_outers,
    [self.depth] + self.type_outer_depths,
    [self.core_types] + self.core_type_outers,
    [self.components] + self.component_outers,
  )
}

///|
fn ComponentScope::get_local_slot(
  self : ComponentScope,
  idx : Int32,
) -> ResolvedTypeSlot? {
  self.slot_arena.get_slot(self.slot_scope_id, idx)
}

///|
fn ComponentScope::get_outer_slot(
  self : ComponentScope,
  ct : Int32,
  idx : Int32,
) -> ResolvedTypeSlot? {
  if ct >= 1 {
    self.outer_slot_frame_ids
    .get(ct - 1)
    .bind(frame_id => self.slot_arena.get_slot(frame_id, idx))
  } else {
    None
  }
}

///|
fn ComponentScope::defining_types_and_rids(
  self : ComponentScope,
  slot : ResolvedTypeSlot,
) -> (Array[@component.TypeDef?], Array[Int32?]) {
  match self.slot_arena.scope_slots(slot.defining_scope_id) {
    Some(slots) => (slots.map(s => s.td), slots.map(s => s.resource_id))
    None => (self.type_table, self.resource_ids)
  }
}

///|
fn ComponentScope::slot_frame_ids(self : ComponentScope) -> Array[Int32] {
  [self.slot_scope_id, ..self.outer_slot_frame_ids]
}

///|
fn ComponentScope::slot_frame_ids_for_typeidx(
  self : ComponentScope,
  tyidx : Int32,
) -> Array[Int32] {
  match self.get_local_slot(tyidx) {
    Some(slot) => slot.outer_frame_ids_for_children
    None => self.slot_frame_ids()
  }
}

///|
fn ComponentScope::outer_types_for_typeidx(
  self : ComponentScope,
  tyidx : Int32,
) -> Array[Array[@component.TypeDef?]] {
  outer_types_of_frame_ids(
    self.slot_arena,
    self.slot_frame_ids_for_typeidx(tyidx),
  )
}

///|
fn ComponentScope::core_type_outers_for_typeidx(
  self : ComponentScope,
  tyidx : Int32,
) -> Array[Array[CoreModuleTypeSignature?]] {
  let frame_len = self.slot_frame_ids_for_typeidx(tyidx).length()
  let all : Array[Array[CoreModuleTypeSignature?]] = [
    self.core_types,
    ..self.core_type_outers,
  ]
  let skip = all.length() - frame_len
  if skip <= 0 {
    all
  } else if skip < all.length() {
    let out : Array[Array[CoreModuleTypeSignature?]] = []
    for i in skip..<all.length() {
      out.push(all[i])
    }
    out
  } else {
    []
  }
}

///|
fn ComponentScope::alloc_resource_id(self : ComponentScope) -> Int32 {
  let rid = self.next_resource_id.val
  self.next_resource_id.val += 1
  rid
}

///|
fn ComponentScope::alloc_value_eq_id(self : ComponentScope) -> Int32 {
  let id = self.next_value_eq_id
  self.next_value_eq_id += 1
  id
}

///|
fn ComponentScope::push_type_slot(
  self : ComponentScope,
  td : @component.TypeDef?,
  is_local_resource~ : Bool = false,
  resource_id~ : Int32? = None,
  known_sig~ : TypeSig? = None,
  size~ : Int32 = 1,
  depth~ : Int32 = 1,
) -> Int32 {
  let idx = self.type_table.length()
  self.type_table.push(td)
  self.local_resource_types.push(is_local_resource)
  self.resource_ids.push(resource_id)
  self.type_sizes.push(size)
  self.type_depths.push(depth)
  self.slot_arena.scopes[self.slot_scope_id].push({
    td,
    resource_id,
    known_sig,
    defining_scope_id: self.slot_scope_id,
    defining_idx: idx,
    outer_frame_ids_for_children: [
      self.slot_scope_id,
      ..self.outer_slot_frame_ids,
    ],
  })
  idx
}

///|
fn ComponentScope::push_aliased_type_slot(
  self : ComponentScope,
  slot : ResolvedTypeSlot,
  is_local_resource~ : Bool = false,
  size~ : Int32 = 1,
  depth~ : Int32 = 1,
) -> Int32 {
  let idx = self.type_table.length()
  self.type_table.push(slot.td)
  self.local_resource_types.push(is_local_resource)
  self.resource_ids.push(slot.resource_id)
  self.type_sizes.push(size)
  self.type_depths.push(depth)
  self.slot_arena.scopes[self.slot_scope_id].push(slot)
  if slot.known_sig is Some(sig) {
    self.known_type_sigs.set(idx, sig)
  }
  idx
}

///|
fn ComponentScope::clone_type_slot(
  self : ComponentScope,
  src_idx : Int32,
) -> Int32 {
  let is_local_resource = if src_idx >= 0 &&
    src_idx < self.local_resource_types.length() {
    self.local_resource_types[src_idx]
  } else {
    false
  }
  let size = if src_idx >= 0 && src_idx < self.type_sizes.length() {
    self.type_sizes[src_idx]
  } else {
    1
  }
  let depth = if src_idx >= 0 && src_idx < self.type_depths.length() {
    self.type_depths[src_idx]
  } else {
    1
  }
  if self.get_local_slot(src_idx) is Some(slot) {
    self.push_aliased_type_slot(slot, is_local_resource~, size~, depth~)
  } else {
    self.push_type_slot(None, is_local_resource~, size~, depth~)
  }
}

///|
fn ComponentScope::alias_outer_type_slot(
  self : ComponentScope,
  ct : Int32,
  src_idx : Int32,
  fallback_td : @component.TypeDef?,
) -> Int32 {
  if self.get_outer_slot(ct, src_idx) is Some(slot) {
    self.push_aliased_type_slot(slot)
  } else {
    self.push_type_slot(fallback_td)
  }
}

///|
fn ComponentScope::set_known_type_sig(
  self : ComponentScope,
  idx : Int32,
  sig : TypeSig,
) -> Unit {
  self.known_type_sigs.set(idx, sig)
  let local_slots = self.slot_arena.scopes[self.slot_scope_id]
  if idx >= 0 && idx < local_slots.length() {
    local_slots[idx] = { ..local_slots[idx], known_sig: Some(sig), }
  }
}

///|
fn ComponentScope::type_sig(
  self : ComponentScope,
  idx : Int32,
  use_known~ : Bool = false,
) -> TypeSig {
  if use_known && self.known_type_sigs.get(idx) is Some(sig) {
    return sig
  }
  if self.get_local_slot(idx) is Some(slot) {
    let target = if use_known { slot } else { { ..slot, known_sig: None, } }
    SlotSigResolver::new(self.slot_arena).resolve_slot(target)
  } else if use_known {
    type_sig_of_typeidx(
      idx,
      self.type_table,
      self.resource_ids,
      known_sigs=self.known_type_sigs,
    )
  } else {
    type_sig_of_typeidx(idx, self.type_table, self.resource_ids)
  }
}

///|
fn ComponentScope::valtype_sig(
  self : ComponentScope,
  ty : @component.ValType,
) -> TypeSig {
  match ty {
    Prim(p) => Prim(p)
    TypeIdx(idx) => self.type_sig(idx, use_known=true)
  }
}

///|
fn ComponentScope::func_sig_of_typeidx(
  self : ComponentScope,
  tyidx : Int32,
) -> FuncSigShape? {
  match self.get_local_slot(tyidx) {
    Some(slot) => SlotSigResolver::new(self.slot_arena).resolve_func_slot(slot)
    None =>
      match self.type_table.get(tyidx).bind(v => v) {
        Some(FuncType(ft)) => Some(self.func_sig(ft, use_known=true))
        _ => None
      }
  }
}

///|
fn ComponentScope::func_sig(
  self : ComponentScope,
  ft : @component.FuncType,
  use_known~ : Bool = false,
) -> FuncSigShape {
  if use_known {
    funcsig_of_functype(
      ft,
      self.type_table,
      self.resource_ids,
      known_sigs=self.known_type_sigs,
    )
  } else {
    funcsig_of_functype(ft, self.type_table, self.resource_ids)
  }
}

///|
fn ComponentScope::consume_value(
  self : ComponentScope,
  idx : Int32,
  section_id : Int32,
) -> Unit raise ComponentValidationError {
  if idx < 0 || idx >= self.counts.value {
    raise InvalidValueIndex(idx)
  }
  if self.used_values.get(idx) == Some(true) {
    raise SectionParseError(section_id, "value index \{idx} already used")
  }
  self.used_values.set(idx, true)
}

///|
fn ComponentScope::check_sortidx(
  self : ComponentScope,
  sortidx : @component.SortIdx,
) -> Unit raise ComponentValidationError {
  check_sortidx(sortidx, self.counts, self.type_table.length())
}

///|
fn ComponentScope::finish(
  self : ComponentScope,
) -> ComponentIndexEntry raise ComponentValidationError {
  if self.export_size > 100000 {
    raise SectionParseError(11, "effective type size exceeds the limit")
  }
  for idx in 0..<self.counts.value {
    if self.used_values.get(idx) != Some(true) {
      raise SectionParseError(
        11,
        "value index \{idx} was not used as part of an instantiation, start function, or export",
      )
    }
  }
  {
    size: self.export_size,
    import_sorts: Some(self.sig.import_sorts),
    import_instance_sigs: Some(self.sig.import_instance_sigs),
    import_instances: Some(self.sig.import_instances),
    import_components: Some(self.sig.import_components),
    import_func_sigs: Some(self.sig.import_func_sigs),
    import_value_sigs: Some(self.sig.import_value_sigs),
    import_value_eq_groups: Some(self.sig.import_value_eq_groups),
    import_instance_resource_exports: Some(
      self.sig.import_instance_resource_exports,
    ),
    import_type_bounds: Some(self.sig.import_type_bounds),
    import_type_sigs: Some(self.sig.import_type_sigs),
    import_core_modules: Some(self.sig.import_core_modules),
    export_sorts: Some(self.sig.export_sorts),
    export_instance_sigs: Some(self.sig.export_instance_sigs),
    export_instance_type_sigs: Some(self.sig.export_instance_type_sigs),
    export_instance_func_sigs: Some(self.sig.export_instance_func_sigs),
    export_instances: Some(self.sig.export_instances),
    export_components: Some(self.sig.export_components),
    export_core_modules: Some(self.sig.export_core_modules),
    export_type_sigs: Some(self.sig.export_type_sigs),
    export_subresources: Some(self.sig.export_subresources),
    export_func_sigs: Some(self.sig.export_func_sigs),
    export_value_sigs: Some(self.sig.export_value_sigs),
    export_value_eq_groups: Some(self.sig.export_value_eq_groups),
  }
}

///|
fn check_typeidx(
  idx : Int32,
  bound : Int32,
) -> Unit raise ComponentValidationError {
  if idx < 0 || idx >= bound {
    raise InvalidTypeIndex(idx)
  }
}

///|
fn check_core_typeidx(
  idx : Int32,
  bound : Int32,
) -> Unit raise ComponentValidationError {
  if idx < 0 || idx >= bound {
    raise InvalidCoreTypeIndex(idx)
  }
}

///|
fn check_sortidx(
  sortidx : @component.SortIdx,
  counts : Counts,
  type_bound : Int32,
) -> Unit raise ComponentValidationError {
  let idx = sortidx.idx
  match sortidx.sort {
    Type => if idx < 0 || idx >= type_bound { raise InvalidTypeIndex(idx) }
    Func => if idx < 0 || idx >= counts.func { raise InvalidFuncIndex(idx) }
    Value => if idx < 0 || idx >= counts.value { raise InvalidValueIndex(idx) }
    Component =>
      if idx < 0 || idx >= counts.component {
        raise InvalidComponentIndex(idx)
      }
    Instance =>
      if idx < 0 || idx >= counts.instance {
        raise InvalidInstanceIndex(idx)
      }
    Core(core_sort) =>
      match core_sort {
        0x00 =>
          if idx < 0 || idx >= counts.core_func {
            raise InvalidCoreFuncIndex(idx)
          }
        0x01 =>
          if idx < 0 || idx >= counts.core_table {
            raise InvalidCoreTableIndex(idx)
          }
        0x02 =>
          if idx < 0 || idx >= counts.core_memory {
            raise InvalidCoreMemoryIndex(idx)
          }
        0x03 =>
          if idx < 0 || idx >= counts.core_global {
            raise InvalidCoreGlobalIndex(idx)
          }
        0x04 =>
          if idx < 0 || idx >= counts.core_tag {
            raise InvalidCoreTagIndex(idx)
          }
        0x05 | 0x10 =>
          if idx < 0 || idx >= counts.core_type {
            raise InvalidCoreTypeIndex(idx)
          }
        0x11 =>
          if idx < 0 || idx >= counts.core_module {
            raise InvalidCoreModuleIndex(idx)
          }
        0x12 =>
          if idx < 0 || idx >= counts.core_instance {
            raise InvalidCoreInstanceIndex(idx)
          }
        _ => raise UnsupportedCoreSort(core_sort)
      }
  }
}

///|
fn count_import(desc : @component.ExternDesc, counts : Counts) -> Unit {
  match desc {
    CoreModuleType(_) => counts.core_module += 1
    FuncType(_) => counts.func += 1
    Value(_) => counts.value += 1
    Type(_) => ()
    ComponentType(_) => counts.component += 1
    InstanceType(_) => counts.instance += 1
  }
}

///|
fn sort_of_externdesc(desc : @component.ExternDesc) -> @component.Sort {
  match desc {
    CoreModuleType(_) => Core(0x11)
    FuncType(_) => Func
    Value(_) => Value
    Type(_) => Type
    ComponentType(_) => Component
    InstanceType(_) => Instance
  }
}

///|
fn count_alias(
  sort : @component.Sort,
  counts : Counts,
) -> Unit raise ComponentValidationError {
  match sort {
    Func => counts.func += 1
    Value => counts.value += 1
    Type => ()
    Component => counts.component += 1
    Instance => counts.instance += 1
    Core(core_sort) =>
      match core_sort {
        0x00 => counts.core_func += 1
        0x01 => counts.core_table += 1
        0x02 => counts.core_memory += 1
        0x03 => counts.core_global += 1
        0x04 => counts.core_tag += 1
        0x05 | 0x10 => counts.core_type += 1
        0x11 => counts.core_module += 1
        0x12 => counts.core_instance += 1
        _ => raise UnsupportedCoreSort(core_sort)
      }
  }
}

///|
fn count_canon(c : @component.Canon, counts : Counts) -> Unit {
  match c {
    Lift(_, _, _) => counts.func += 1
    _ => counts.core_func += 1
  }
}

///|
fn outer_type_of_alias(
  type_outers : Array[Array[@component.TypeDef?]],
  count : Int32,
  idx : Int32,
) -> @component.TypeDef? raise ComponentValidationError {
  if count <= 0 || count > type_outers.length() {
    raise InvalidTypeIndex(idx)
  }
  let tbl = type_outers[count - 1]
  check_typeidx(idx, tbl.length())
  tbl[idx]
}

///|
fn outer_core_type_of_alias(
  core_type_outers : Array[Array[CoreModuleTypeSignature?]],
  count : Int32,
  idx : Int32,
) -> CoreModuleTypeSignature? raise ComponentValidationError {
  if count <= 0 || count > core_type_outers.length() {
    raise InvalidCoreTypeIndex(idx)
  }
  let tbl = core_type_outers[count - 1]
  check_core_typeidx(idx, tbl.length())
  tbl[idx]
}
