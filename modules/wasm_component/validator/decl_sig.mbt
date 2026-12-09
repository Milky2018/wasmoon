///|
/// Unified single-pass interface signature extractor for `InstanceType` and
/// `ComponentType` declarations.

///|
priv struct DeclSigExtractor {
  arena : SlotArena
  owner_def_id : Int32
  mut next_decl_ordinal : Int32
  local_scope_id : Int32
  outer_frame_ids : Array[Int32]
  child_outer_frame_ids : Array[Int32]
  core_type_outers : Array[Array[CoreTypeEntry?]]
  local_core_types : Array[CoreTypeEntry?]
  core_subtype_pool : CoreSubtypePool
  local_instances : Array[InstanceIndexEntry]
  local_values : Array[(TypeSig, Int32)]
  resolver : SlotSigResolver
  alloc_rid : () -> Int32
  alloc_val_eq_id : () -> Int32
  visiting_slots : Map[(Int32, Int32), Bool]
}

///|
fn DeclSigExtractor::new(
  owner_def_id : Int32,
  outer_frame_ids : Array[Int32],
  arena : SlotArena,
  alloc_rid : () -> Int32,
  alloc_val_eq_id : () -> Int32,
  visiting_slots : Map[(Int32, Int32), Bool],
) -> DeclSigExtractor {
  let local_scope_id = arena.alloc_scope()
  {
    arena,
    owner_def_id,
    next_decl_ordinal: 0,
    local_scope_id,
    outer_frame_ids,
    child_outer_frame_ids: [local_scope_id, ..outer_frame_ids],
    core_type_outers: arena.core_outers_for_frames(outer_frame_ids),
    local_core_types: arena.core_scopes[local_scope_id],
    core_subtype_pool: CoreSubtypePool::new(),
    local_instances: [],
    local_values: [],
    resolver: SlotSigResolver::new(arena),
    alloc_rid,
    alloc_val_eq_id,
    visiting_slots,
  }
}

///|
fn DeclSigExtractor::alloc_decl_def_id(self : DeclSigExtractor) -> Int32 {
  let ordinal = self.next_decl_ordinal
  self.next_decl_ordinal += 1
  self.arena.intern_decl_def_id(self.owner_def_id, ordinal, self.alloc_rid)
}

///|
fn DeclSigExtractor::local_slots(
  self : DeclSigExtractor,
) -> Array[ResolvedTypeSlot] {
  self.arena.scopes[self.local_scope_id]
}

///|
fn DeclSigExtractor::push_placeholder_slot(
  self : DeclSigExtractor,
) -> ResolvedTypeSlot {
  let def_id = self.alloc_decl_def_id()
  let slots = self.local_slots()
  let slot : ResolvedTypeSlot = {
    td: None,
    resource_id: None,
    def_id,
    known_sig: None,
    defining_scope_id: self.local_scope_id,
    defining_idx: slots.length(),
    outer_frame_ids_for_children: self.child_outer_frame_ids,
    rid_subst: Map([]),
  }
  slots.push(slot)
  slot
}

///|
fn DeclSigExtractor::lookup_slot(
  self : DeclSigExtractor,
  idx : Int32,
) -> ResolvedTypeSlot? {
  lookup_slot_in_local_or_outer(
    idx,
    self.local_slots(),
    self.outer_frame_ids,
    self.arena,
  )
}

///|
fn DeclSigExtractor::lookup_core_type(
  self : DeclSigExtractor,
  idx : Int32,
) -> CoreModuleTypeSignature? {
  let entry = if idx >= 0 && idx < self.local_core_types.length() {
    self.local_core_types[idx]
  } else {
    self.core_type_outers.get(0).bind(scope => scope.get(idx)).bind(v => v)
  }
  match entry {
    Some(Module(mod_sig)) => Some(mod_sig)
    _ => None
  }
}

///|
fn DeclSigExtractor::on_core_type(
  self : DeclSigExtractor,
  bytes : Bytes,
  strict~ : Bool,
) -> Unit raise ComponentValidationError {
  if strict {
    for
      entry in parse_single_component_core_type(
        bytes,
        self.local_core_types,
        self.core_type_outers,
        self.core_subtype_pool,
        allow_prefixed=true,
        check_outer_bounds=false,
        raise_detail_error=true,
      ) {
      self.local_core_types.push(Some(entry))
    }
  } else {
    try
      parse_single_component_core_type(
        bytes,
        self.local_core_types,
        self.core_type_outers,
        self.core_subtype_pool,
        allow_prefixed=true,
        check_outer_bounds=false,
        raise_detail_error=false,
      )
    catch {
      _ => self.local_core_types.push(None)
    } noraise {
      group =>
        for entry in group {
          self.local_core_types.push(Some(entry))
        }
    }
  }
}

///|
fn DeclSigExtractor::on_type_def(
  self : DeclSigExtractor,
  td : @component.TypeDef,
) -> Unit {
  let rid = if td is ResourceType(_, _, _, _) {
    Some((self.alloc_rid)())
  } else {
    None
  }
  let def_id = rid.unwrap_or_else(() => self.alloc_decl_def_id())
  let slots = self.local_slots()
  slots.push({
    td: Some(td),
    resource_id: rid,
    def_id,
    known_sig: None,
    defining_scope_id: self.local_scope_id,
    defining_idx: slots.length(),
    outer_frame_ids_for_children: self.child_outer_frame_ids,
    rid_subst: Map([]),
  })
}

///|
fn DeclSigExtractor::on_alias_outer(
  self : DeclSigExtractor,
  kind : Int32,
  count : Int32,
  idx : Int32,
) -> Unit {
  if kind == 0x03 {
    match
      resolve_outer_slot_alias(
        count,
        idx,
        self.local_slots(),
        self.outer_frame_ids,
        self.arena,
      ) {
      Some(slot) => self.local_slots().push(slot)
      None => ignore(self.push_placeholder_slot())
    }
  } else if kind == 0x110 {
    let aliased = if count == 0 {
      self.local_core_types.get(idx).bind(v => v)
    } else if count >= 1 {
      self.core_type_outers
      .get(count - 1)
      .bind(scope => scope.get(idx))
      .bind(v => v)
    } else {
      None
    }
    self.local_core_types.push(aliased)
  }
}

///|
fn DeclSigExtractor::on_alias_instance_export(
  self : DeclSigExtractor,
  kind : Int32,
  inst_idx : Int32,
  export_name : String,
) -> Unit {
  let exported = self.local_instances
    .get(inst_idx)
    .bind(inst => inst.exports.get(export_name))
  if kind == 0x03 {
    match exported {
      Some(Type(slot=Some(slot), ..)) => self.local_slots().push(slot)
      _ => ignore(self.push_placeholder_slot())
    }
  } else if kind == 0x02 {
    match exported {
      Some(Value(sig~, eq_id~)) =>
        self.local_values.push(
          (sig.unwrap_or(Other), eq_id.unwrap_or_else(self.alloc_val_eq_id)),
        )
      _ => self.local_values.push((Other, (self.alloc_val_eq_id)()))
    }
  } else if kind == 0x05 {
    match exported {
      Some(Instance(sub_entry)) => self.local_instances.push(sub_entry)
      _ => self.local_instances.push(InstanceIndexEntry::unknown())
    }
  }
}

///|
fn DeclSigExtractor::eval_externdesc(
  self : DeclSigExtractor,
  desc : @component.ExternDesc,
) -> ExternSig {
  match desc {
    Type(SubResource) => {
      let rid = (self.alloc_rid)()
      let td : @component.TypeDef = ResourceType(-1, 0x7f, None, HostDefined)
      let slots = self.local_slots()
      let slot : ResolvedTypeSlot = {
        td: Some(td),
        resource_id: Some(rid),
        def_id: rid,
        known_sig: None,
        defining_scope_id: self.local_scope_id,
        defining_idx: slots.length(),
        outer_frame_ids_for_children: self.child_outer_frame_ids,
        rid_subst: Map([]),
      }
      slots.push(slot)
      Type(
        sig=Resource(rid, def_id=rid),
        is_sub_resource=true,
        exported_info=Some(Resource(rid)),
        slot=Some(slot),
      )
    }
    Type(Eq(idx)) => {
      let fresh_def_id = self.alloc_decl_def_id()
      let (slot, sig) = match self.lookup_slot(idx) {
        Some(src) => {
          let raw_sig = self.resolver.resolve_slot(src)
          let sig = typesig_with_top_def_id(raw_sig, fresh_def_id)
          let updated = slot_with_def_id(src, fresh_def_id)
          self.local_slots().push(updated)
          (updated, sig)
        }
        None => {
          let ph = self.push_placeholder_slot()
          (ph, Other)
        }
      }
      Type(
        sig~,
        is_sub_resource=false,
        exported_info=Some(Opaque),
        slot=Some(slot),
      )
    }
    FuncType(ft_idx) =>
      Func(
        self.lookup_slot(ft_idx).bind(s => self.resolver.resolve_func_slot(s)),
      )
    Value(Type(vt)) => {
      let sig = resolve_decl_valtype(
        vt,
        self.local_slots(),
        self.outer_frame_ids,
        self.arena,
        self.resolver,
      )
      let eq_id = (self.alloc_val_eq_id)()
      self.local_values.push((sig, eq_id))
      Value(sig=Some(sig), eq_id=Some(eq_id))
    }
    Value(Eq(val_idx)) => {
      let (sig, eq_id) = self.local_values
        .get(val_idx)
        .unwrap_or_else(() => (Other, (self.alloc_val_eq_id)()))
      self.local_values.push((sig, eq_id))
      Value(sig=Some(sig), eq_id=Some(eq_id))
    }
    InstanceType(inst_tyidx) => {
      let inst_entry = match self.lookup_slot(inst_tyidx) {
        Some(slot) if slot.td is Some(InstanceType(sub_decls)) => {
          let key = (slot.defining_scope_id, slot.defining_idx)
          if self.visiting_slots.get(key) == Some(true) {
            InstanceIndexEntry::unknown()
          } else {
            self.visiting_slots.set(key, true)
            let sub = extract_instancetype_entry(
              sub_decls,
              slot.def_id,
              slot.outer_frame_ids_for_children,
              self.arena,
              self.alloc_rid,
              self.alloc_val_eq_id,
              self.visiting_slots,
            )
            ignore(self.visiting_slots.remove(key))
            if slot.rid_subst.is_empty() {
              sub
            } else {
              {
                ..sub,
                exports: extern_map_subst_resources(sub.exports, slot.rid_subst),
              }
            }
          }
        }
        Some(slot) if slot.td is Some(InstanceTypeEmpty) =>
          InstanceIndexEntry::empty(interface_role=Export)
        _ => InstanceIndexEntry::unknown()
      }
      self.local_instances.push(inst_entry)
      Instance(inst_entry)
    }
    ComponentType(comp_tyidx) => {
      let comp_entry = match self.lookup_slot(comp_tyidx) {
        Some(slot) if slot.td is Some(ComponentType(sub_decls)) => {
          let key = (slot.defining_scope_id, slot.defining_idx)
          if self.visiting_slots.get(key) == Some(true) {
            ComponentIndexEntry::unknown(1)
          } else {
            self.visiting_slots.set(key, true)
            let sub = try
              extract_componenttype_entry(
                sub_decls,
                slot.def_id,
                slot.outer_frame_ids_for_children,
                self.arena,
                self.alloc_rid,
                self.alloc_val_eq_id,
                self.visiting_slots,
              )
            catch {
              _ => ComponentIndexEntry::unknown(1)
            } noraise {
              v => component_entry_subst_resources(v, slot.rid_subst)
            }
            ignore(self.visiting_slots.remove(key))
            sub
          }
        }
        _ => ComponentIndexEntry::unknown(1)
      }
      Component(comp_entry)
    }
    CoreModuleType(core_tyidx) =>
      match self.lookup_core_type(core_tyidx) {
        Some(mod_sig) =>
          CoreModule({
            definition: None,
            export_kinds: Some(mod_sig.export_kinds),
            export_types: Some(mod_sig.export_types),
            import_types: Some(mod_sig.imports),
          })
        None => CoreModule(CoreModuleIndexEntry::unknown())
      }
  }
}

///|
fn extract_instancetype_entry(
  decls : Array[@component.InstanceDecl],
  owner_def_id : Int32,
  outer_frame_ids : Array[Int32],
  arena : SlotArena,
  alloc_rid : () -> Int32,
  alloc_val_eq_id : () -> Int32,
  visiting_slots : Map[(Int32, Int32), Bool],
  interface_role~ : InstanceInterfaceRole = Export,
  size~ : Int32 = 1,
) -> InstanceIndexEntry {
  let ext = DeclSigExtractor::new(
    owner_def_id, outer_frame_ids, arena, alloc_rid, alloc_val_eq_id, visiting_slots,
  )
  let exports : Map[String, ExternSig] = Map([])
  for d in decls {
    match d {
      CoreType(bytes) =>
        try ext.on_core_type(bytes, strict=false) catch {
          _ => ()
        } noraise {
          _ => ()
        }
      Type(t) => ext.on_type_def(t)
      AliasOuter(kind, count, idx) => ext.on_alias_outer(kind, count, idx)
      AliasInstanceExport(kind, inst_idx, name) =>
        ext.on_alias_instance_export(kind, inst_idx, name)
      Export(name, _, desc) => exports.set(name, ext.eval_externdesc(desc))
    }
  }
  {
    size,
    known: true,
    exports,
    type_indices: None,
    function_indices: None,
    interface_role,
  }
}

///|
fn extract_componenttype_entry(
  decls : Array[@component.ComponentDecl],
  owner_def_id : Int32,
  outer_frame_ids : Array[Int32],
  arena : SlotArena,
  alloc_rid : () -> Int32,
  alloc_val_eq_id : () -> Int32,
  visiting_slots : Map[(Int32, Int32), Bool],
  size~ : Int32 = 1,
  strict_core~ : Bool = false,
) -> ComponentIndexEntry raise ComponentValidationError {
  let ext = DeclSigExtractor::new(
    owner_def_id, outer_frame_ids, arena, alloc_rid, alloc_val_eq_id, visiting_slots,
  )
  let imports : Map[String, ExternSig] = Map([])
  let exports : Map[String, ExternSig] = Map([])
  for d in decls {
    match d {
      CoreType(bytes) => ext.on_core_type(bytes, strict=strict_core)
      Type(t) => ext.on_type_def(t)
      AliasOuter(kind, count, idx) => ext.on_alias_outer(kind, count, idx)
      AliasInstanceExport(kind, inst_idx, name) =>
        ext.on_alias_instance_export(kind, inst_idx, name)
      Import(name, _, desc) => imports.set(name, ext.eval_externdesc(desc))
      Export(name, _, desc) => exports.set(name, ext.eval_externdesc(desc))
    }
  }
  { size, known: true, imports, exports, }
}
