///|
/// Scoped index spaces and unified interface representations for a single
/// concrete component.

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
/// Algebraic representation of a single imported or exported item on a
/// component or instance interface.
priv enum ExternSig {
  Type(
    sig~ : TypeSig,
    is_sub_resource~ : Bool,
    exported_info~ : ExportedTypeInfo?,
    slot~ : ResolvedTypeSlot?,
  )
  Func(FuncSigShape?)
  Value(sig~ : TypeSig?, eq_id~ : Int32?)
  Instance(InstanceIndexEntry)
  Component(ComponentIndexEntry)
  CoreModule(CoreModuleIndexEntry)
  Other(@component.Sort)
}

///|
fn ExternSig::sort(self : ExternSig) -> @component.Sort {
  match self {
    Type(..) => Type
    Func(_) => Func
    Value(..) => Value
    Instance(_) => Instance
    Component(_) => Component
    CoreModule(_) => Core(0x11)
    Other(sort) => sort
  }
}

///|
priv enum InstanceInterfaceRole {
  Local
  Import
  Export
}

///|
priv struct InstanceIndexEntry {
  size : Int32
  known : Bool
  exports : Map[String, ExternSig]
  type_indices : Array[Int32]?
  function_indices : Array[Int32]?
  interface_role : InstanceInterfaceRole
}

///|
fn InstanceIndexEntry::unknown() -> InstanceIndexEntry {
  {
    size: 1,
    known: false,
    exports: Map([]),
    type_indices: None,
    function_indices: None,
    interface_role: Local,
  }
}

///|
fn InstanceIndexEntry::empty(
  interface_role~ : InstanceInterfaceRole = Local,
  size~ : Int32 = 1,
) -> InstanceIndexEntry {
  {
    size,
    known: true,
    exports: Map([]),
    type_indices: None,
    function_indices: None,
    interface_role,
  }
}

///|
priv struct ComponentIndexEntry {
  size : Int32
  known : Bool
  imports : Map[String, ExternSig]
  exports : Map[String, ExternSig]
}

///|
fn ComponentIndexEntry::unknown(size : Int32) -> ComponentIndexEntry {
  { size, known: false, imports: Map([]), exports: Map([]), }
}

///|
priv struct ScopeTypes {
  table : Array[@component.TypeDef?]
  slot_arena : SlotArena
  slot_scope_id : Int32
  outer_slot_frame_ids : Array[Int32]
  known_sigs : Map[Int32, TypeSig]
  owned_resource_ids : Map[Int32, Bool]
  defined_resource_ids : Map[Int32, Bool]
  local_resources : Array[Bool]
  resource_ids : Array[Int32?]
  sizes : Array[Int32]
  depths : Array[Int32]
}

///|
priv struct ScopeOuters {
  types : Array[Array[@component.TypeDef?]]
  type_sizes : Array[Array[Int32]]
  resource_ids : Array[Array[Int32?]]
  type_depths : Array[Int32]
  core_types : Array[Array[CoreTypeEntry?]]
  core_modules : Array[Array[CoreModuleIndexEntry]]
  components : Array[Array[ComponentIndexEntry]]
}

///|
priv struct ScopeCore {
  types : Array[CoreTypeEntry?]
  subtype_pool : CoreSubtypePool
  modules : Array[CoreModuleIndexEntry]
  func_types : Array[CoreFuncEntry?]
  table_types : Array[CoreTableEntry?]
  memory_types : Array[@types.MemoryType?]
  global_types : Array[CoreGlobalEntry?]
  tag_types : Array[CoreFuncEntry?]
  instances : Array[CoreInstanceIndexEntry]
  mut context_type : @types.ValueType?
}

///|
priv struct ScopeValues {
  types : Array[TypeSig?]
  eq_groups : Array[Int32]
  mut next_eq_id : Int32
  instance_export_eq_ids : Map[(Int32, String), Int32]
  used : Map[Int32, Bool]
}

///|
priv struct ScopeItems {
  components : Array[ComponentIndexEntry]
  instances : Array[InstanceIndexEntry]
  func_slots : Array[ResolvedTypeSlot?]
  func_sig_shapes : Array[FuncSigShape?]
  imported_func_indices : Map[Int32, Bool]
}

///|
priv struct ScopeInterface {
  mut export_size : Int32
  named_types : Map[Int32, Int32]
  import_named_types : Map[Int32, Int32]
  seen_imports : Map[String, String]
  seen_exports : Map[String, String]
  import_resources : Map[String, Int32]
  export_resources : Map[String, Int32]
  imports : Map[String, ExternSig]
  exports : Map[String, ExternSig]
}

///|
priv struct ComponentScope {
  is_root : Bool
  validated_core_by_bytes : Map[Bytes, @core_validator.ValidatedModule]
  cfg : ComponentValidationConfig
  depth : Int32
  counts : Counts
  next_resource_id : Ref[Int32]
  types : ScopeTypes
  outers : ScopeOuters
  core : ScopeCore
  values : ScopeValues
  items : ScopeItems
  iface : ScopeInterface
}

///|
fn ComponentScope::root(cfg : ComponentValidationConfig) -> ComponentScope {
  ComponentScope::with_outers(
    true,
    cfg,
    0,
    Ref(1),
    SlotArena::new(),
    [],
    {
      types: [],
      type_sizes: [],
      resource_ids: [],
      type_depths: [],
      core_types: [],
      core_modules: [],
      components: [],
    },
    validated_core_by_bytes=Map([]),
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
  outers : ScopeOuters,
  validated_core_by_bytes~ : Map[Bytes, @core_validator.ValidatedModule],
) -> ComponentScope {
  let slot_scope_id = slot_arena.alloc_scope()
  {
    is_root,
    validated_core_by_bytes,
    cfg,
    depth,
    counts: Counts(),
    next_resource_id,
    types: {
      table: [],
      slot_arena,
      slot_scope_id,
      outer_slot_frame_ids,
      known_sigs: Map([]),
      owned_resource_ids: Map([]),
      defined_resource_ids: Map([]),
      local_resources: [],
      resource_ids: [],
      sizes: [],
      depths: [],
    },
    outers,
    core: {
      types: slot_arena.core_scopes[slot_scope_id],
      subtype_pool: CoreSubtypePool::new(),
      modules: [],
      func_types: [],
      table_types: [],
      memory_types: [],
      global_types: [],
      tag_types: [],
      instances: [],
      context_type: None,
    },
    values: {
      types: [],
      eq_groups: [],
      next_eq_id: 0,
      instance_export_eq_ids: Map([]),
      used: Map([]),
    },
    items: {
      components: [],
      instances: [],
      func_slots: [],
      func_sig_shapes: [],
      imported_func_indices: Map([]),
    },
    iface: {
      export_size: 1,
      named_types: Map([]),
      import_named_types: Map([]),
      seen_imports: Map([]),
      seen_exports: Map([]),
      import_resources: Map([]),
      export_resources: Map([]),
      imports: Map([]),
      exports: Map([]),
    },
  }
}

///|
fn ComponentScope::nested_scope(self : ComponentScope) -> ComponentScope {
  ComponentScope::with_outers(
    false,
    self.cfg,
    self.depth + 1,
    self.next_resource_id,
    self.types.slot_arena,
    [self.types.slot_scope_id, ..self.types.outer_slot_frame_ids],
    {
      types: [self.types.table, ..self.outers.types],
      type_sizes: [self.types.sizes, ..self.outers.type_sizes],
      resource_ids: [self.types.resource_ids, ..self.outers.resource_ids],
      type_depths: [self.depth, ..self.outers.type_depths],
      core_types: [self.core.types, ..self.outers.core_types],
      core_modules: [self.core.modules, ..self.outers.core_modules],
      components: [self.items.components, ..self.outers.components],
    },
    validated_core_by_bytes=self.validated_core_by_bytes,
  )
}

///|
fn ComponentScope::get_local_slot(
  self : ComponentScope,
  idx : Int32,
) -> ResolvedTypeSlot? {
  self.types.slot_arena.get_slot(self.types.slot_scope_id, idx)
}

///|
fn ComponentScope::get_outer_slot(
  self : ComponentScope,
  ct : Int32,
  idx : Int32,
) -> ResolvedTypeSlot? {
  if ct >= 1 {
    self.types.outer_slot_frame_ids
    .get(ct - 1)
    .bind(frame_id => self.types.slot_arena.get_slot(frame_id, idx))
  } else {
    None
  }
}

///|
fn ComponentScope::slot_frame_ids(self : ComponentScope) -> Array[Int32] {
  [self.types.slot_scope_id, ..self.types.outer_slot_frame_ids]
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
fn collect_extern_map_type_sigs(
  externs : Map[String, ExternSig],
  out : Array[TypeSig],
) -> Unit {
  for (_, ext) in externs.iter() {
    match ext {
      Type(sig~, ..) =>
        if sig != Other && !typesig_named_in_interface(sig, out) {
          out.push(sig)
        }
      Instance(inst) => collect_extern_map_type_sigs(inst.exports, out)
      _ => ()
    }
  }
}

///|
fn ComponentScope::named_type_sigs(
  self : ComponentScope,
  named_map : Map[Int32, Int32],
) -> Array[TypeSig] {
  let named_sigs : Array[TypeSig] = []
  for (k, _) in named_map.iter() {
    let sig = self.type_sig(k, use_known=true)
    if sig != Other && !typesig_named_in_interface(sig, named_sigs) {
      named_sigs.push(sig)
    }
  }
  named_sigs
}

///|
fn check_instance_entry_sigs_valid_in_interface(
  entry : InstanceIndexEntry,
  enclosing_sigs : Array[TypeSig],
  as_instance~ : Bool,
  effective_as_instance~ : Bool,
) -> Bool {
  let local_sigs = enclosing_sigs.copy()
  for (_, ext) in entry.exports.iter() {
    if ext is Type(sig~, is_sub_resource~, ..) {
      if is_sub_resource {
        if as_instance &&
          sig != Other &&
          !typesig_named_in_interface(sig, local_sigs) {
          local_sigs.push(sig)
        }
      } else {
        let with_self = local_sigs.copy()
        if sig != Other && !typesig_named_in_interface(sig, with_self) {
          with_self.push(sig)
        }
        if !typesig_valid_in_interface(sig, with_self) {
          return false
        }
        if effective_as_instance &&
          sig != Other &&
          !typesig_named_in_interface(sig, local_sigs) {
          local_sigs.push(sig)
        }
      }
    }
  }
  for (_, ext) in entry.exports.iter() {
    match ext {
      Func(Some(fsig)) =>
        if !funcsig_valid_in_interface(fsig, local_sigs) {
          return false
        }
      Func(None) => return false
      Value(sig=Some(vsig), ..) =>
        if !typesig_valid_in_interface(vsig, local_sigs) {
          return false
        }
      Instance(sub) =>
        if !check_instance_entry_sigs_valid_in_interface(
            sub,
            local_sigs,
            as_instance=effective_as_instance,
            effective_as_instance~,
          ) {
          return false
        }
      _ => ()
    }
  }
  true
}

///|
fn ComponentScope::instancetype_idx_valid_in_interface(
  self : ComponentScope,
  tyidx : Int32,
  check_named_idx : Int32,
  named_map : Map[Int32, Int32],
  is_import~ : Bool,
  as_instance~ : Bool,
) -> Bool {
  let is_foreign = match self.get_local_slot(tyidx) {
    Some(slot) => slot.defining_scope_id != self.types.slot_scope_id
    None => false
  }
  if is_foreign {
    let effective_as_instance = as_instance ||
      named_map.get(check_named_idx) is Some(_)
    let entry = self.extract_instance_type_at(tyidx)
    let named_sigs = if is_import {
      self.import_named_type_sigs()
    } else {
      self.export_named_type_sigs(named_map~)
    }
    return check_instance_entry_sigs_valid_in_interface(
      entry,
      named_sigs,
      as_instance~,
      effective_as_instance~,
    )
  }
  instancetype_valid_for_use_as_interface(
    tyidx,
    self.types.table,
    [self.types.table, ..self.outers.types],
    enclosing_named_types=named_map,
    as_instance~,
    named_check_idx=check_named_idx,
  )
}

///|
fn ComponentScope::import_named_type_sigs(
  self : ComponentScope,
) -> Array[TypeSig] {
  let named_sigs = self.named_type_sigs(self.iface.import_named_types)
  collect_extern_map_type_sigs(self.iface.imports, named_sigs)
  named_sigs
}

///|
fn ComponentScope::export_named_type_sigs(
  self : ComponentScope,
  named_map~ : Map[Int32, Int32] = self.iface.named_types,
) -> Array[TypeSig] {
  let named_sigs = self.named_type_sigs(named_map)
  collect_extern_map_type_sigs(self.iface.imports, named_sigs)
  collect_extern_map_type_sigs(self.iface.exports, named_sigs)
  named_sigs
}

///|
fn ComponentScope::alloc_resource_id(self : ComponentScope) -> Int32 {
  let rid = self.next_resource_id.val
  self.next_resource_id.val += 1
  rid
}

///|
fn ComponentScope::alloc_value_eq_id(self : ComponentScope) -> Int32 {
  let id = self.values.next_eq_id
  self.values.next_eq_id += 1
  id
}

///|
fn ComponentScope::push_type_slot(
  self : ComponentScope,
  td : @component.TypeDef?,
  is_local_resource~ : Bool = false,
  resource_id~ : Int32? = None,
  def_id~ : Int32? = None,
  known_sig~ : TypeSig? = None,
  size~ : Int32 = 1,
  depth~ : Int32 = 1,
) -> Int32 {
  let idx = self.types.table.length()
  let resolved_def_id = match (def_id, resource_id) {
    (Some(id), _) | (None, Some(id)) => id
    (None, None) => self.alloc_resource_id()
  }
  self.types.table.push(td)
  self.types.local_resources.push(is_local_resource)
  self.types.resource_ids.push(resource_id)
  self.types.sizes.push(size)
  self.types.depths.push(depth)
  self.types.slot_arena.scopes[self.types.slot_scope_id].push({
    td,
    resource_id,
    def_id: resolved_def_id,
    known_sig,
    defining_scope_id: self.types.slot_scope_id,
    defining_idx: idx,
    outer_frame_ids_for_children: self.slot_frame_ids(),
    rid_subst: Map([]),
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
  let idx = self.types.table.length()
  self.types.table.push(slot.td)
  self.types.local_resources.push(is_local_resource)
  self.types.resource_ids.push(slot.resource_id)
  self.types.sizes.push(size)
  self.types.depths.push(depth)
  self.types.slot_arena.scopes[self.types.slot_scope_id].push(slot)
  if slot.known_sig is Some(sig) {
    self.types.known_sigs.set(idx, sig)
  }
  idx
}

///|
fn ComponentScope::clone_type_slot(
  self : ComponentScope,
  src_idx : Int32,
  fresh_def_id~ : Int32? = None,
) -> Int32 {
  let is_local_resource = self.types.local_resources
    .get(src_idx)
    .unwrap_or(false)
  let size = self.types.sizes.get(src_idx).unwrap_or(1)
  let depth = self.types.depths.get(src_idx).unwrap_or(1)
  match self.get_local_slot(src_idx) {
    Some(slot) => {
      let cloned = match fresh_def_id {
        Some(fid) => slot_with_def_id(slot, fid)
        None => slot
      }
      self.push_aliased_type_slot(cloned, is_local_resource~, size~, depth~)
    }
    None =>
      self.push_type_slot(
        None,
        is_local_resource~,
        def_id=fresh_def_id,
        size~,
        depth~,
      )
  }
}

///|
fn ComponentScope::alias_outer_type_slot(
  self : ComponentScope,
  ct : Int32,
  src_idx : Int32,
  fallback_td : @component.TypeDef?,
) -> Int32 {
  match self.get_outer_slot(ct, src_idx) {
    Some(slot) => self.push_aliased_type_slot(slot)
    None => self.push_type_slot(fallback_td)
  }
}

///|
fn ComponentScope::set_known_type_sig(
  self : ComponentScope,
  idx : Int32,
  sig : TypeSig,
) -> Unit {
  self.types.known_sigs.set(idx, sig)
  let local_slots = self.types.slot_arena.scopes[self.types.slot_scope_id]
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
  if use_known && self.types.known_sigs.get(idx) is Some(sig) {
    return sig
  }
  if self.get_local_slot(idx) is Some(slot) {
    let target = if use_known { slot } else { { ..slot, known_sig: None, } }
    SlotSigResolver::new(self.types.slot_arena).resolve_slot(target)
  } else if use_known {
    type_sig_of_typeidx(
      idx,
      self.types.table,
      self.types.resource_ids,
      known_sigs=self.types.known_sigs,
    )
  } else {
    type_sig_of_typeidx(idx, self.types.table, self.types.resource_ids)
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
    Some(slot) =>
      SlotSigResolver::new(self.types.slot_arena).resolve_func_slot(slot)
    None =>
      match self.types.table.get(tyidx).bind(v => v) {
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
      self.types.table,
      self.types.resource_ids,
      known_sigs=self.types.known_sigs,
    )
  } else {
    funcsig_of_functype(ft, self.types.table, self.types.resource_ids)
  }
}

///|
fn ComponentScope::func_sig_at(
  self : ComponentScope,
  idx : Int32,
) -> FuncSigShape? {
  if self.items.func_sig_shapes.get(idx).bind(v => v) is Some(sig) {
    return Some(sig)
  }
  self.items.func_slots
  .get(idx)
  .bind(v => v)
  .bind(slot => {
    SlotSigResolver::new(self.types.slot_arena).resolve_func_slot(slot)
  })
}

///|
fn ComponentScope::find_type_idx_by_sig(
  self : ComponentScope,
  target : TypeSig,
) -> Int32? {
  if target is Other {
    return None
  }
  for i in 0..<self.types.table.length() {
    if typesig_same_defined_type(self.type_sig(i, use_known=true), target) {
      return Some(i)
    }
  }
  None
}

///|
fn ComponentScope::extract_instance_type_at(
  self : ComponentScope,
  tyidx : Int32,
  interface_role~ : InstanceInterfaceRole = Export,
  size~ : Int32 = 1,
) -> InstanceIndexEntry {
  match self.types.table.get(tyidx).bind(v => v) {
    Some(InstanceType(decls)) => {
      let slot_opt = self.get_local_slot(tyidx)
      let owner_def_id = slot_opt
        .map(s => s.def_id)
        .unwrap_or_else(() => self.alloc_resource_id())
      let entry = extract_instancetype_entry(
        decls,
        owner_def_id,
        self.slot_frame_ids_for_typeidx(tyidx),
        self.types.slot_arena,
        () => self.alloc_resource_id(),
        () => self.alloc_value_eq_id(),
        Map([]),
        interface_role~,
        size~,
      )
      match slot_opt {
        Some(slot) if !slot.rid_subst.is_empty() =>
          {
            ..entry,
            exports: extern_map_subst_resources(entry.exports, slot.rid_subst),
          }
        _ => entry
      }
    }
    Some(InstanceTypeEmpty) => InstanceIndexEntry::empty(interface_role~, size~)
    _ => InstanceIndexEntry::unknown()
  }
}

///|
fn ComponentScope::component_entry_of_typeidx(
  self : ComponentScope,
  tyidx : Int32,
  size~ : Int32 = 1,
) -> ComponentIndexEntry raise ComponentValidationError {
  match self.types.table.get(tyidx).bind(v => v) {
    Some(ComponentType(decls)) => {
      let slot_opt = self.get_local_slot(tyidx)
      let owner_def_id = slot_opt
        .map(s => s.def_id)
        .unwrap_or_else(() => self.alloc_resource_id())
      let entry = extract_componenttype_entry(
        decls,
        owner_def_id,
        self.slot_frame_ids_for_typeidx(tyidx),
        self.types.slot_arena,
        () => self.alloc_resource_id(),
        () => self.alloc_value_eq_id(),
        Map([]),
        size~,
        strict_core=true,
      )
      match slot_opt {
        Some(slot) if !slot.rid_subst.is_empty() =>
          component_entry_subst_resources(entry, slot.rid_subst)
        _ => entry
      }
    }
    _ => ComponentIndexEntry::unknown(size)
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
  if self.values.used.get(idx) == Some(true) {
    raise SectionParseError(section_id, "value index \{idx} already used")
  }
  self.values.used.set(idx, true)
}

///|
fn ComponentScope::check_sortidx(
  self : ComponentScope,
  sortidx : @component.SortIdx,
) -> Unit raise ComponentValidationError {
  check_sortidx(sortidx, self.counts, self.types.table.length())
}

///|

///|
fn collect_slot_resource_ids(
  slot : ResolvedTypeSlot,
  arena : SlotArena,
  alloc_rid : () -> Int32,
  alloc_val_eq_id : () -> Int32,
  out : Map[Int32, Bool],
  visiting : Map[(Int32, Int32), Bool],
) -> Unit {
  let key = (slot.defining_scope_id, slot.defining_idx)
  if visiting.get(key) == Some(true) {
    return
  }
  let resolver = SlotSigResolver::new(arena)
  let sig = resolver.resolve_slot(slot)
  if !(sig is Other) {
    typesig_collect_resource_ids(sig, out)
    return
  }
  visiting.set(key, true)
  match slot.td {
    Some(FuncType(_)) =>
      if resolver.resolve_func_slot(slot) is Some(fsig) {
        for p in fsig.params {
          typesig_collect_resource_ids(p.ty, out)
        }
        if fsig.result is Some(r) {
          typesig_collect_resource_ids(r, out)
        }
      }
    Some(InstanceType(decls)) => {
      let entry = extract_instancetype_entry(
        decls,
        slot.def_id,
        slot.outer_frame_ids_for_children,
        arena,
        alloc_rid,
        alloc_val_eq_id,
        Map([]),
      )
      let exports = if slot.rid_subst.is_empty() {
        entry.exports
      } else {
        extern_map_subst_resources(entry.exports, slot.rid_subst)
      }
      collect_extern_map_resource_ids(
        exports, arena, alloc_rid, alloc_val_eq_id, out, visiting,
      )
    }
    Some(ComponentType(decls)) =>
      try
        extract_componenttype_entry(
          decls,
          slot.def_id,
          slot.outer_frame_ids_for_children,
          arena,
          alloc_rid,
          alloc_val_eq_id,
          Map([]),
        )
      catch {
        _ => ()
      } noraise {
        raw_comp => {
          let comp = component_entry_subst_resources(raw_comp, slot.rid_subst)
          collect_extern_map_resource_ids(
            comp.imports,
            arena,
            alloc_rid,
            alloc_val_eq_id,
            out,
            visiting,
          )
          collect_extern_map_resource_ids(
            comp.exports,
            arena,
            alloc_rid,
            alloc_val_eq_id,
            out,
            visiting,
          )
        }
      }
    _ => ()
  }
  ignore(visiting.remove(key))
}

///|
fn collect_extern_map_resource_ids(
  externs : Map[String, ExternSig],
  arena : SlotArena,
  alloc_rid : () -> Int32,
  alloc_val_eq_id : () -> Int32,
  out : Map[Int32, Bool],
  visiting : Map[(Int32, Int32), Bool],
) -> Unit {
  for (_, ext) in externs.iter() {
    match ext {
      Type(sig~, slot~, ..) => {
        typesig_collect_resource_ids(sig, out)
        if sig is Other && slot is Some(s) {
          collect_slot_resource_ids(
            s, arena, alloc_rid, alloc_val_eq_id, out, visiting,
          )
        }
      }
      Func(Some(fsig)) => {
        for p in fsig.params {
          typesig_collect_resource_ids(p.ty, out)
        }
        if fsig.result is Some(r) {
          typesig_collect_resource_ids(r, out)
        }
      }
      Value(sig=Some(vsig), ..) => typesig_collect_resource_ids(vsig, out)
      Instance(inst) =>
        collect_extern_map_resource_ids(
          inst.exports,
          arena,
          alloc_rid,
          alloc_val_eq_id,
          out,
          visiting,
        )
      Component(comp) => {
        collect_extern_map_resource_ids(
          comp.imports,
          arena,
          alloc_rid,
          alloc_val_eq_id,
          out,
          visiting,
        )
        collect_extern_map_resource_ids(
          comp.exports,
          arena,
          alloc_rid,
          alloc_val_eq_id,
          out,
          visiting,
        )
      }
      _ => ()
    }
  }
}

///|
fn collect_exported_resource_defs(
  externs : Map[String, ExternSig],
  out : Map[Int32, Bool],
) -> Unit {
  for (_, ext) in externs.iter() {
    match ext {
      Type(sig=Resource(rid, def_id=_), ..) => out.set(rid, true)
      Instance(inst) => collect_exported_resource_defs(inst.exports, out)
      _ => ()
    }
  }
}

///|
fn ComponentScope::finish(
  self : ComponentScope,
) -> ComponentIndexEntry raise ComponentValidationError {
  if self.iface.export_size > 100000 {
    raise SectionParseError(11, "effective type size exceeds the limit")
  }
  for idx in 0..<self.counts.value {
    if self.values.used.get(idx) != Some(true) {
      raise SectionParseError(
        11,
        "value index \{idx} was not used as part of an instantiation, start function, or export",
      )
    }
  }
  if !self.types.owned_resource_ids.is_empty() {
    let import_rids : Map[Int32, Bool] = Map([])
    collect_extern_map_resource_ids(
      self.iface.imports,
      self.types.slot_arena,
      () => self.alloc_resource_id(),
      () => self.alloc_value_eq_id(),
      import_rids,
      Map([]),
    )
    for (rid, _) in import_rids.iter() {
      if self.types.owned_resource_ids.get(rid) == Some(true) {
        raise SectionParseError(10, "local resource type found in imports")
      }
    }
    let exported_res_defs : Map[Int32, Bool] = Map([])
    collect_exported_resource_defs(self.iface.exports, exported_res_defs)
    let export_rids : Map[Int32, Bool] = Map([])
    collect_extern_map_resource_ids(
      self.iface.exports,
      self.types.slot_arena,
      () => self.alloc_resource_id(),
      () => self.alloc_value_eq_id(),
      export_rids,
      Map([]),
    )
    for (rid, _) in export_rids.iter() {
      if self.types.owned_resource_ids.get(rid) == Some(true) &&
        exported_res_defs.get(rid) != Some(true) {
        raise SectionParseError(
          11, "local resource type found in export but not exported itself",
        )
      }
    }
  }
  {
    size: self.iface.export_size,
    known: true,
    imports: self.iface.imports,
    exports: self.iface.exports,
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
    Instance => counts.instance += 1
    Component => counts.component += 1
    Type => ()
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
  core_type_outers : Array[Array[CoreTypeEntry?]],
  count : Int32,
  idx : Int32,
) -> CoreTypeEntry? raise ComponentValidationError {
  if count <= 0 || count > core_type_outers.length() {
    raise InvalidCoreTypeIndex(idx)
  }
  let tbl = core_type_outers[count - 1]
  check_core_typeidx(idx, tbl.length())
  tbl[idx]
}

///|
fn outer_component_of_alias(
  component_outers : Array[Array[ComponentIndexEntry]],
  count : Int32,
  idx : Int32,
) -> ComponentIndexEntry raise ComponentValidationError {
  if count <= 0 || count > component_outers.length() {
    raise InvalidComponentIndex(idx)
  }
  let tbl = component_outers[count - 1]
  if idx < 0 || idx >= tbl.length() {
    raise InvalidComponentIndex(idx)
  }
  tbl[idx]
}

///|
fn outer_core_module_of_alias(
  core_module_outers : Array[Array[CoreModuleIndexEntry]],
  count : Int32,
  idx : Int32,
) -> CoreModuleIndexEntry raise ComponentValidationError {
  if count <= 0 || count > core_module_outers.length() {
    raise InvalidCoreModuleIndex(idx)
  }
  let tbl = core_module_outers[count - 1]
  if idx < 0 || idx >= tbl.length() {
    raise InvalidCoreModuleIndex(idx)
  }
  tbl[idx]
}
