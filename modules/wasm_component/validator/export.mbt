///|
/// Component export section (Section 11) validation on `ComponentScope`.

///|
fn ComponentScope::exported_func_slot(
  self : ComponentScope,
  e : @component.Export,
) -> ResolvedTypeSlot? {
  if e.desc is Some(FuncType(tyidx)) {
    return self.get_local_slot(tyidx)
  }
  self.items.func_slots.get(e.sortidx.idx).bind(v => v)
}

///|
fn ComponentScope::exported_func_sig(
  self : ComponentScope,
  e : @component.Export,
) -> FuncSigShape? {
  if e.desc is Some(FuncType(tyidx)) &&
    self.func_sig_of_typeidx(tyidx) is Some(sig) {
    return Some(sig)
  }
  self.func_sig_at(e.sortidx.idx)
}

///|
fn ComponentScope::validate_exported_type_interface(
  self : ComponentScope,
  idx : Int32,
) -> Unit raise ComponentValidationError {
  let is_foreign = match self.get_local_slot(idx) {
    Some(slot) => slot.defining_scope_id != self.types.slot_scope_id
    None => false
  }
  let had = self.iface.named_types.get(idx) is Some(_)
  if !had {
    self.iface.named_types.set(idx, 1)
  }
  let valid = if is_foreign {
    typesig_valid_in_interface(
      self.type_sig(idx, use_known=true),
      self.export_named_type_sigs(),
    )
  } else {
    valtype_valid_for_type_import_export(
      TypeIdx(idx),
      self.types.table,
      self.types.resource_ids,
      self.iface.named_types,
      Map([]),
    )
  }
  if !had {
    ignore(self.iface.named_types.remove(idx))
  }
  if !valid {
    raise SectionParseError(11, "type not valid to be used as export")
  }
  if (
      self.types.table.get(idx).bind(v => v) is Some(InstanceType(_)) ||
      self.types.table.get(idx).bind(v => v) is Some(InstanceTypeEmpty)
    ) &&
    !self.instancetype_idx_valid_in_interface(
      idx,
      idx,
      self.iface.named_types,
      is_import=false,
      as_instance=false,
    ) {
    raise SectionParseError(11, "type not valid to be used as export")
  }
}

///|
fn ComponentScope::collect_instance_exported_type_idxs(
  self : ComponentScope,
  entry : InstanceIndexEntry,
) -> Array[Int32] {
  let exported_type_idxs : Array[Int32] = []
  let seen : Map[Int32, Int32] = Map([])
  fn push_unique(t : Int32) -> Unit {
    if seen.get(t) is None {
      seen.set(t, 1)
      exported_type_idxs.push(t)
    }
  }

  fn walk(inst : InstanceIndexEntry) -> Unit {
    if inst.type_indices is Some(t_idxs) {
      for t in t_idxs {
        push_unique(t)
      }
    }
    for (_, ext) in inst.exports.iter() {
      match ext {
        Type(sig~, exported_info~, ..) => {
          if exported_info is Some(Existing(t)) {
            push_unique(t)
          }
          if self.find_type_idx_by_sig(sig) is Some(t) {
            push_unique(t)
          }
        }
        Instance(sub) => walk(sub)
        _ => ()
      }
    }
  }

  walk(entry)
  exported_type_idxs
}

///|
fn ComponentScope::validate_instance_entry_interface(
  self : ComponentScope,
  entry : InstanceIndexEntry,
  inst_named : Map[Int32, Int32],
  named_sigs : Array[TypeSig],
) -> Unit raise ComponentValidationError {
  for (_, ext) in entry.exports.iter() {
    match ext {
      Type(sig~, ..) =>
        if !typesig_valid_in_interface(sig, named_sigs) {
          raise SectionParseError(11, "instance not valid to be used as export")
        }
      Value(sig=Some(vsig), ..) =>
        if !typesig_valid_in_interface(vsig, named_sigs) {
          raise SectionParseError(11, "instance not valid to be used as export")
        }
      Instance(sub) =>
        self.validate_instance_entry_interface(sub, inst_named, named_sigs)
      _ => ()
    }
  }
  if entry.function_indices is Some(f_idxs) {
    for f in f_idxs {
      match self.items.func_slots.get(f).bind(v => v) {
        Some(slot) if slot.defining_scope_id == self.types.slot_scope_id &&
          slot.td is Some(FuncType(ft)) =>
          if !functype_valid_in_interface(
              ft,
              self.types.table,
              self.types.resource_ids,
              inst_named,
            ) {
            raise SectionParseError(
              11, "instance not valid to be used as export",
            )
          }
        _ =>
          if self.func_sig_at(f) is Some(sig) &&
            !funcsig_valid_in_interface(sig, named_sigs) {
            raise SectionParseError(
              11, "instance not valid to be used as export",
            )
          }
      }
    }
    return
  }
  for (_, ext) in entry.exports.iter() {
    match ext {
      Func(Some(sig)) =>
        if !funcsig_valid_in_interface(sig, named_sigs) {
          raise SectionParseError(11, "instance not valid to be used as export")
        }
      Func(None) =>
        raise SectionParseError(11, "instance not valid to be used as export")
      _ => ()
    }
  }
}

///|
fn ComponentScope::validate_exported_instance_interface(
  self : ComponentScope,
  inst_idx : Int32,
) -> Unit raise ComponentValidationError {
  if inst_idx < 0 || inst_idx >= self.counts.instance {
    return
  }
  let entry = self.items.instances
    .get(inst_idx)
    .unwrap_or_else(InstanceIndexEntry::unknown)
  let exported_type_idxs = self.collect_instance_exported_type_idxs(entry)
  let inst_named : Map[Int32, Int32] = Map([])
  for (k, v) in self.iface.named_types.iter() {
    inst_named.set(k, v)
  }
  for t in exported_type_idxs {
    inst_named.set(t, 1)
  }
  for t in exported_type_idxs {
    let is_foreign = match self.get_local_slot(t) {
      Some(slot) => slot.defining_scope_id != self.types.slot_scope_id
      None => false
    }
    if !is_foreign &&
      !valtype_valid_in_interface(
        TypeIdx(t),
        self.types.table,
        self.types.resource_ids,
        inst_named,
        Map([]),
      ) {
      raise SectionParseError(11, "instance not valid to be used as export")
    }
  }
  for t in exported_type_idxs {
    self.iface.named_types.set(t, 1)
  }

  let named_sigs = self.export_named_type_sigs(named_map=inst_named)
  collect_extern_map_type_sigs(entry.exports, named_sigs)
  self.validate_instance_entry_interface(entry, inst_named, named_sigs)
}

///|
fn ComponentScope::add_export_item_size(
  self : ComponentScope,
  sort : @component.Sort,
  idx : Int32,
) -> Unit {
  let delta = match sort {
    Instance =>
      self.items.instances.get(idx).map(entry => entry.size).unwrap_or(1)
    Type => self.types.sizes.get(idx).unwrap_or(1)
    Component => self.items.components.get(idx).map(c => c.size).unwrap_or(1)
    _ => 1
  }
  self.iface.export_size = add_type_size(self.iface.export_size, delta)
}

///|
fn ComponentScope::validate_exported_func_interface(
  self : ComponentScope,
  e : @component.Export,
  name_opt : String?,
) -> Unit raise ComponentValidationError {
  guard e.sortidx.idx >= 0 && e.sortidx.idx < self.items.func_slots.length() else {
    return
  }
  match self.exported_func_slot(e) {
    Some(slot) if slot.defining_scope_id == self.types.slot_scope_id &&
      slot.td is Some(FuncType(ft)) => {
      if name_opt is Some(name) {
        validate_bracketed_func_name(
          11,
          name,
          ft,
          self.types.table,
          self.types.resource_ids,
          self.iface.export_resources,
        )
      }
      if !functype_valid_in_interface(
          ft,
          self.types.table,
          self.types.resource_ids,
          self.iface.named_types,
        ) {
        raise SectionParseError(11, "func not valid to be used as export")
      }
    }
    _ => {
      guard self.exported_func_sig(e) is Some(sig) else { return }
      if name_opt is Some(name) {
        validate_bracketed_func_sig(
          11,
          name,
          sig,
          self,
          self.iface.export_resources,
        )
      }
      if !funcsig_valid_in_interface(sig, self.export_named_type_sigs()) {
        raise SectionParseError(11, "func not valid to be used as export")
      }
    }
  }
}

///|
priv struct ExportAscriptionResult {
  ascribed_resource_id : Int32?
  exported_type_def_id : Int32?
  exported_value_eq_id : Int32?
  ascribed_instance : InstanceIndexEntry?
  ascribed_component : ComponentIndexEntry?
  ascribed_core_module : CoreModuleIndexEntry?
  ascribed_value_sig : TypeSig?
}

///|
fn ComponentScope::validate_export_ascription(
  self : ComponentScope,
  e : @component.Export,
  ascribed_resource_id : Int32?,
  exported_type_def_id : Int32?,
  exported_value_eq_id : Int32?,
) -> ExportAscriptionResult raise ComponentValidationError {
  let mut ascribed_instance : InstanceIndexEntry? = None
  let mut ascribed_component : ComponentIndexEntry? = None
  let mut ascribed_core_module : CoreModuleIndexEntry? = None
  let mut ascribed_value_sig : TypeSig? = None

  match (e.sortidx.sort, e.desc) {
    (Func, Some(FuncType(tyidx))) => {
      let expected_sig = self.func_sig_of_typeidx(tyidx)
      let actual_sig = self.func_sig_at(e.sortidx.idx)
      match (actual_sig, expected_sig) {
        (Some(actual), Some(expected)) =>
          if actual != expected {
            raise AscribedExportTypeIncompatible
          }
        (_, None) => raise AscribedExportTypeIncompatible
        _ => ()
      }
    }
    (Type, Some(Type(Eq(tyidx)))) => {
      let actual_sig = self.type_sig(e.sortidx.idx, use_known=true)
      let expected_sig = self.type_sig(tyidx, use_known=true)
      if actual_sig != Other && expected_sig != Other {
        if actual_sig != expected_sig {
          raise AscribedExportTypeIncompatible
        }
      } else {
        check_type_slot_subtype(
          "type",
          self.get_local_slot(e.sortidx.idx),
          actual_sig,
          self.get_local_slot(tyidx),
          expected_sig,
          Map([]),
          Map([]),
          Some(self.types.slot_arena),
          Some(() => self.alloc_resource_id()),
          Some(() => self.alloc_value_eq_id()),
          ExportAscription,
        )
      }
    }
    (Instance, Some(InstanceType(tyidx))) => {
      guard tyidx >= 0 && tyidx < self.types.table.length() else {
        raise AscribedExportTypeIncompatible
      }
      if !self.instancetype_idx_valid_in_interface(
          tyidx,
          tyidx,
          self.iface.named_types,
          is_import=false,
          as_instance=true,
        ) {
        raise SectionParseError(11, "instance not valid to be used as export")
      }
      let actual_entry_opt = self.items.instances.get(e.sortidx.idx)
      let actual_size = actual_entry_opt.map(entry => entry.size).unwrap_or(1)
      let expected_entry = self.extract_instance_type_at(
        tyidx,
        interface_role=Export,
        size=actual_size,
      )
      check_instance_export_sorts(
        actual_entry_opt,
        expected_entry,
        InstantiateArg,
      )
      if actual_entry_opt is Some(actual_entry) {
        let eq_group_mapping : Map[Int32, Int32] = Map([])
        let next_fallback_id : Ref[Int32] = Ref(-1)
        check_instance_entry_subtype(
          actual_entry,
          expected_entry,
          Map([]),
          Map([]),
          (_vname, exp_eq_id, act_eq_opt) => {
            let act_eq_id = match act_eq_opt {
              Some(id) => id
              None => {
                let id = next_fallback_id.val
                next_fallback_id.val -= 1
                id
              }
            }
            match eq_group_mapping.get(exp_eq_id) {
              None => eq_group_mapping.set(exp_eq_id, act_eq_id)
              Some(prev) =>
                if prev != act_eq_id {
                  raise AscribedExportTypeIncompatible
                }
            }
          },
          ExportAscription,
          arena=Some(self.types.slot_arena),
          alloc_rid=Some(() => self.alloc_resource_id()),
          alloc_val_eq_id=Some(() => self.alloc_value_eq_id()),
        )
      }
      ascribed_instance = Some(expected_entry)
    }
    (Component, Some(ComponentType(tyidx))) => {
      guard tyidx >= 0 &&
        tyidx < self.types.table.length() &&
        self.types.table[tyidx] is Some(ComponentType(_)) else {
        raise AscribedExportTypeIncompatible
      }
      let actual_size = self.items.components
        .get(e.sortidx.idx)
        .map(c => c.size)
        .unwrap_or(1)
      let expected_comp = self.component_entry_of_typeidx(
        tyidx,
        size=actual_size,
      )
      if self.items.components.get(e.sortidx.idx) is Some(actual_comp) {
        check_component_subtype(
          actual_comp,
          expected_comp,
          ExportAscription,
          arena=Some(self.types.slot_arena),
          alloc_rid=Some(() => self.alloc_resource_id()),
          alloc_val_eq_id=Some(() => self.alloc_value_eq_id()),
        )
      }
      ascribed_component = Some(expected_comp)
    }
    (Core(0x11), Some(CoreModuleType(core_tyidx))) => {
      guard self.core.types.get(core_tyidx)
        is Some(Some(Module(expected_mod_sig))) else {
        raise CoreTypeIndexNotModuleType(core_tyidx)
      }
      let expected_mod : CoreModuleIndexEntry = {
        definition: None,
        export_kinds: Some(expected_mod_sig.export_kinds),
        export_types: Some(expected_mod_sig.export_types),
        import_types: Some(expected_mod_sig.imports),
      }
      if self.core.modules.get(e.sortidx.idx) is Some(actual_mod) {
        check_core_module_entry_subtype(
          actual_mod,
          expected_mod,
          ExportAscription,
        )
      }
      ascribed_core_module = Some(expected_mod)
    }
    (Value, Some(Value(bound))) => {
      let expected_sig = match bound {
        Type(vt) => {
          if !valtype_valid_in_interface(
              vt,
              self.types.table,
              self.types.resource_ids,
              self.iface.named_types,
              Map([]),
            ) {
            raise SectionParseError(11, "value not valid to be used as export")
          }
          Some(self.valtype_sig(vt))
        }
        Eq(eq_idx) => {
          if self.values.eq_groups.get(e.sortidx.idx) !=
            self.values.eq_groups.get(eq_idx) {
            raise AscribedExportTypeIncompatible
          }
          self.values.types.get(eq_idx).bind(v => v)
        }
      }
      let actual_sig = self.values.types.get(e.sortidx.idx).bind(v => v)
      if (actual_sig, expected_sig) is (Some(actual), Some(expected)) &&
        actual != Other &&
        expected != Other &&
        actual != expected {
        raise AscribedExportTypeIncompatible
      }
      ascribed_value_sig = expected_sig
    }
    _ => ()
  }

  {
    ascribed_resource_id,
    exported_type_def_id,
    exported_value_eq_id,
    ascribed_instance,
    ascribed_component,
    ascribed_core_module,
    ascribed_value_sig,
  }
}

///|
fn mark_owned_resources_in_extern_map(
  exports : Map[String, ExternSig],
  owned_resource_ids : Map[Int32, Bool],
) -> Map[String, ExternSig] {
  if owned_resource_ids.is_empty() {
    return exports
  }
  let out : Map[String, ExternSig] = Map([])
  for (k, ext) in exports.iter() {
    let updated : ExternSig = match ext {
      Type(sig=Resource(rid, def_id~), is_sub_resource~, exported_info~, slot~) =>
        if !is_sub_resource && owned_resource_ids.get(rid) == Some(true) {
          Type(
            sig=Resource(rid, def_id~),
            is_sub_resource=true,
            exported_info~,
            slot~,
          )
        } else {
          ext
        }
      Instance(sub) =>
        Instance({
          ..sub,
          exports: mark_owned_resources_in_extern_map(
            sub.exports,
            owned_resource_ids,
          ),
        })
      _ => ext
    }
    out.set(k, updated)
  }
  out
}

///|
fn ComponentScope::build_export_extern_sig(
  self : ComponentScope,
  e : @component.Export,
  res : ExportAscriptionResult,
) -> ExternSig {
  let idx = e.sortidx.idx
  match e.sortidx.sort {
    Type => {
      let effective_idx = match e.desc {
        Some(Type(Eq(ascribed_tyidx))) => ascribed_tyidx
        _ => idx
      }
      let base_sig = self.type_sig(effective_idx, use_known=true)
      let sig = match (res.ascribed_resource_id, res.exported_type_def_id) {
        (Some(rid), _) => TypeSig::Resource(rid, def_id=rid)
        (None, Some(fid)) => typesig_with_top_def_id(base_sig, fid)
        (None, None) => base_sig
      }
      let is_sub_resource = res.ascribed_resource_id is Some(_) ||
        (
          sig is Resource(rid, def_id=_) &&
          self.types.owned_resource_ids.get(rid) == Some(true)
        )
      let slot = match (res.ascribed_resource_id, res.exported_type_def_id) {
        (Some(_), _) => None
        (None, Some(fid)) =>
          self.get_local_slot(effective_idx).map(s => slot_with_def_id(s, fid))
        (None, None) => self.get_local_slot(effective_idx)
      }
      Type(sig~, is_sub_resource~, exported_info=None, slot~)
    }
    Func => Func(self.exported_func_sig(e))
    Value => {
      let sig = match res.ascribed_value_sig {
        Some(s) => Some(s)
        None => self.values.types.get(idx).bind(v => v)
      }
      Value(sig~, eq_id=res.exported_value_eq_id)
    }
    Instance => {
      let inst = res.ascribed_instance.unwrap_or_else(() => {
        let base = self.items.instances
          .get(idx)
          .unwrap_or_else(InstanceIndexEntry::unknown)
        let role = if base.interface_role is Import { Import } else { Export }
        { ..base, interface_role: role, }
      })
      Instance({
        ..inst,
        exports: mark_owned_resources_in_extern_map(
          inst.exports,
          self.types.owned_resource_ids,
        ),
      })
    }
    Component => {
      let comp = res.ascribed_component.unwrap_or_else(() => {
        self.items.components
        .get(idx)
        .unwrap_or_else(() => ComponentIndexEntry::unknown(1))
      })
      Component(comp)
    }
    Core(0x11) => {
      let m = res.ascribed_core_module.unwrap_or_else(() => {
        self.core.modules.get(idx).unwrap_or_else(CoreModuleIndexEntry::unknown)
      })
      CoreModule(m)
    }
    other => Other(other)
  }
}

///|
fn ComponentScope::record_export_alias(
  self : ComponentScope,
  e : @component.Export,
  name_opt : String?,
  res : ExportAscriptionResult,
) -> Unit raise ComponentValidationError {
  if e.sortidx.sort is Type {
    let alias_idx = match res.ascribed_resource_id {
      Some(rid) =>
        self.push_type_slot(
          Some(ResourceType(-1, 0x7f, None, HostDefined)),
          resource_id=Some(rid),
        )
      None => {
        let effective_idx = match e.desc {
          Some(Type(Eq(ascribed_tyidx))) => ascribed_tyidx
          _ => e.sortidx.idx
        }
        self.clone_type_slot(
          effective_idx,
          fresh_def_id=res.exported_type_def_id,
        )
      }
    }
    self.iface.named_types.set(alias_idx, 1)
    if name_opt is Some(name) &&
      self.type_sig(alias_idx, use_known=true) is Resource(_, def_id=_) {
      self.iface.export_resources.set(name, alias_idx)
    }
  } else {
    count_alias(e.sortidx.sort, self.counts)
    let idx = e.sortidx.idx
    match e.sortidx.sort {
      Func => {
        self.items.func_slots.push(self.exported_func_slot(e))
        self.items.func_sig_shapes.push(self.exported_func_sig(e))
      }
      Value => {
        let new_val_idx = self.counts.value - 1
        let val_sig = match res.ascribed_value_sig {
          Some(s) => Some(s)
          None => self.values.types.get(idx).bind(v => v)
        }
        let eq_id = res.exported_value_eq_id.unwrap_or_else(() => {
          self.values.eq_groups
          .get(idx)
          .unwrap_or_else(() => self.alloc_value_eq_id())
        })
        self.values.types.push(val_sig)
        self.values.eq_groups.push(eq_id)
        self.values.used.set(new_val_idx, true)
      }
      Instance => {
        if e.desc is Some(InstanceType(ascribed_tyidx)) {
          self.iface.named_types.set(ascribed_tyidx, 1)
        }
        if res.ascribed_instance is None &&
          idx >= 0 &&
          idx < self.items.instances.length() {
          let orig = self.items.instances[idx]
          if orig.interface_role is Local {
            self.items.instances[idx] = { ..orig, interface_role: Export, }
          }
        }
        let source = res.ascribed_instance.unwrap_or_else(() => {
          self.items.instances
          .get(idx)
          .unwrap_or_else(InstanceIndexEntry::unknown)
        })
        let role = if source.interface_role is Import { Import } else { Export }
        self.items.instances.push({ ..source, interface_role: role, })
      }
      Component =>
        self.items.components.push(
          res.ascribed_component.unwrap_or_else(() => {
            self.items.components
            .get(idx)
            .unwrap_or_else(() => ComponentIndexEntry::unknown(1))
          }),
        )
      Core(0x00) =>
        self.core.func_types.push(
          self.core.func_types.get(idx).bind(value => value),
        )
      Core(0x01) =>
        self.core.table_types.push(
          self.core.table_types.get(idx).bind(value => value),
        )
      Core(0x02) =>
        self.core.memory_types.push(
          self.core.memory_types.get(idx).bind(value => value),
        )
      Core(0x03) =>
        self.core.global_types.push(
          self.core.global_types.get(idx).bind(value => value),
        )
      Core(0x04) =>
        self.core.tag_types.push(
          self.core.tag_types.get(idx).bind(value => value),
        )
      Core(0x11) =>
        self.core.modules.push(
          res.ascribed_core_module.unwrap_or_else(() => {
            self.core.modules
            .get(idx)
            .unwrap_or_else(CoreModuleIndexEntry::unknown)
          }),
        )
      Core(0x12) =>
        self.core.instances.push(
          self.core.instances
          .get(idx)
          .unwrap_or_else(CoreInstanceIndexEntry::unknown),
        )
      _ => ()
    }
  }
  let alias_delta = match e.sortidx.sort {
    Instance =>
      self.items.instances.last().map(entry => entry.size).unwrap_or(1)
    Type => self.types.sizes.last().unwrap_or(1)
    Component =>
      self.items.components.last().map(entry => entry.size).unwrap_or(1)
    _ => 1
  }
  self.iface.export_size = add_type_size(self.iface.export_size, alias_delta)
}

///|
fn ComponentScope::validate_one_export(
  self : ComponentScope,
  e : @component.Export,
) -> Unit raise ComponentValidationError {
  validate_export_name(e.name, self.cfg)
  validate_name_attributes(
    11,
    exportname_to_bytes(e.name),
    e.attributes,
    e.sortidx.sort,
    self.cfg,
  )
  if self.is_root && e.sortidx.sort is Component {
    raise SectionParseError(
      11, "exporting a component from the root component is not supported",
    )
  }
  let name_opt = exportname_to_string(e.name)
  if name_opt is Some(name) {
    self.iface.export_size = add_type_size(
      self.iface.export_size,
      name.length(),
    )
    let key = if self.cfg.wit_names { wit_conflict_key(name) } else { name }
    match self.iface.seen_exports.get(key) {
      Some(prev) =>
        if prev == name {
          raise DuplicateExportName(name)
        } else {
          raise SectionParseError(
            11,
            "export name `\{name}` conflicts with previous name `\{prev}`",
          )
        }
      None => self.iface.seen_exports.set(key, name)
    }
    if parse_bracket_resource_name(name) is Some(_) && !(e.sortidx.sort is Func) {
      raise SectionParseError(11, "is not a func")
    }
  }
  if e.sortidx.sort is Core(core_sort) && core_sort != 0x11 {
    raise SectionParseError(11, "unsupported component export sort")
  }
  if self.is_root &&
    e.sortidx.sort is Func &&
    self.items.imported_func_indices.get(e.sortidx.idx) == Some(true) {
    raise ExportedImportedFunc(e.sortidx.idx)
  }
  self.check_sortidx(e.sortidx)
  if e.sortidx.sort is Value {
    self.consume_value(e.sortidx.idx, 11)
  }
  if e.desc is Some(d) {
    validate_externdesc(
      d,
      self.types.table,
      self.counts.core_type,
      value_bound=self.counts.value,
    )
    if sort_of_externdesc(d) != e.sortidx.sort {
      raise AscribedExportTypeIncompatible
    }
  }

  let ascribed_resource_id = if e.sortidx.sort is Type &&
    e.desc is Some(Type(SubResource)) {
    if !(self.type_sig(e.sortidx.idx, use_known=true) is Resource(_, def_id=_)) {
      raise AscribedExportTypeIncompatible
    }
    let rid = self.alloc_resource_id()
    self.types.owned_resource_ids.set(rid, true)
    Some(rid)
  } else {
    None
  }
  let exported_type_def_id = if e.sortidx.sort is Type &&
    ascribed_resource_id is None {
    Some(self.alloc_resource_id())
  } else {
    None
  }
  let exported_value_eq_id = if e.sortidx.sort is Value {
    let eq_id = match e.desc {
      Some(Value(Type(_))) => self.alloc_value_eq_id()
      _ =>
        self.values.eq_groups
        .get(e.sortidx.idx)
        .unwrap_or_else(() => self.alloc_value_eq_id())
    }
    Some(eq_id)
  } else {
    None
  }

  match e.sortidx.sort {
    Type => {
      let check_idx = match e.desc {
        Some(Type(Eq(ascribed_tyidx))) => ascribed_tyidx
        _ => e.sortidx.idx
      }
      self.validate_exported_type_interface(check_idx)
    }
    Func => self.validate_exported_func_interface(e, name_opt)
    Instance =>
      if e.desc is None {
        self.validate_exported_instance_interface(e.sortidx.idx)
      }
    Value =>
      if e.desc is None &&
        self.values.types.get(e.sortidx.idx).bind(v => v) is Some(vsig) &&
        !typesig_valid_in_interface(vsig, self.export_named_type_sigs()) {
        raise SectionParseError(11, "value not valid to be used as export")
      }
    _ => ()
  }

  self.add_export_item_size(e.sortidx.sort, e.sortidx.idx)
  let ascription = self.validate_export_ascription(
    e, ascribed_resource_id, exported_type_def_id, exported_value_eq_id,
  )
  if name_opt is Some(name) {
    self.iface.exports.set(name, self.build_export_extern_sig(e, ascription))
  }
  self.record_export_alias(e, name_opt, ascription)
}

///|
fn ComponentScope::validate_exports(
  self : ComponentScope,
  exports : Array[@component.Export],
) -> Unit raise ComponentValidationError {
  for e in exports {
    self.validate_one_export(e)
  }
}
