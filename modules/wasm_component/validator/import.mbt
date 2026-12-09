///|
/// Component import section (Section 10) validation on `ComponentScope`.

///|
fn ComponentScope::validate_imported_func(
  self : ComponentScope,
  name_opt : String?,
  tyidx : Int32,
) -> Unit raise ComponentValidationError {
  match self.types.table[tyidx] {
    Some(FuncType(ft)) => {
      let sig = self
        .func_sig_of_typeidx(tyidx)
        .unwrap_or_else(() => self.func_sig(ft))
      let is_foreign_slot = match self.get_local_slot(tyidx) {
        Some(slot) => slot.defining_scope_id != self.types.slot_scope_id
        None => false
      }
      if is_foreign_slot {
        if name_opt is Some(name) {
          validate_bracketed_func_sig(
            10,
            name,
            sig,
            self,
            self.iface.import_resources,
          )
        }
        if !funcsig_valid_in_interface(sig, self.import_named_type_sigs()) {
          raise SectionParseError(10, "func not valid to be used as import")
        }
      } else {
        if name_opt is Some(name) {
          validate_bracketed_func_name(
            10,
            name,
            ft,
            self.types.table,
            self.types.resource_ids,
            self.iface.import_resources,
          )
        }
        if !functype_valid_in_interface(
            ft,
            self.types.table,
            self.types.resource_ids,
            self.iface.import_named_types,
          ) {
          raise SectionParseError(10, "func not valid to be used as import")
        }
      }
      self.items.func_slots.push(self.get_local_slot(tyidx))
      self.items.func_sig_shapes.push(Some(sig))
      if name_opt is Some(name) {
        self.iface.imports.set(name, Func(Some(sig)))
      }
    }
    _ => {
      self.items.func_slots.push(None)
      self.items.func_sig_shapes.push(None)
      if name_opt is Some(name) {
        self.iface.imports.set(name, Func(None))
      }
    }
  }
  self.items.imported_func_indices.set(self.counts.func, true)
}

///|
fn ComponentScope::validate_imported_instance(
  self : ComponentScope,
  name_opt : String?,
  tyidx : Int32,
) -> Unit raise ComponentValidationError {
  if self.types.table[tyidx] is Some(_) &&
    !self.instancetype_idx_valid_in_interface(
      tyidx,
      tyidx,
      self.iface.import_named_types,
      is_import=true,
      as_instance=true,
    ) {
    raise SectionParseError(10, "instance not valid to be used as import")
  }
  let entry = self.extract_instance_type_at(tyidx, interface_role=Import)
  self.iface.named_types.set(tyidx, 1)
  self.iface.import_named_types.set(tyidx, 1)
  if name_opt is Some(name) {
    self.iface.imports.set(name, Instance(entry))
  }
  self.items.instances.push(entry)
}

///|
fn ComponentScope::validate_imported_component(
  self : ComponentScope,
  name_opt : String?,
  tyidx : Int32,
) -> Unit raise ComponentValidationError {
  let entry = self.component_entry_of_typeidx(tyidx)
  if name_opt is Some(name) {
    self.iface.imports.set(name, Component(entry))
  }
  self.items.components.push(entry)
}

///|
fn ComponentScope::validate_imported_type(
  self : ComponentScope,
  name_opt : String?,
  bound : @component.TypeBound,
) -> Unit raise ComponentValidationError {
  let new_idx = match bound {
    Eq(tyidx) => {
      let fresh_def_id = self.alloc_resource_id()
      self.clone_type_slot(tyidx, fresh_def_id=Some(fresh_def_id))
    }
    SubResource => {
      let rid = self.alloc_resource_id()
      self.push_type_slot(
        Some(ResourceType(-1, 0x7f, None, HostDefined)),
        resource_id=Some(rid),
      )
    }
  }
  self.iface.named_types.set(new_idx, 1)
  self.iface.import_named_types.set(new_idx, 1)
  if name_opt is Some(name) {
    let slot = self.get_local_slot(new_idx)
    match bound {
      Eq(_) => {
        let sig = self.type_sig(new_idx, use_known=true)
        if sig is Resource(_, def_id=_) {
          self.iface.import_resources.set(name, new_idx)
        }
        self.iface.imports.set(
          name,
          Type(sig~, is_sub_resource=false, exported_info=None, slot~),
        )
      }
      SubResource => {
        self.iface.import_resources.set(name, new_idx)
        self.iface.imports.set(
          name,
          Type(
            sig=self.type_sig(new_idx),
            is_sub_resource=true,
            exported_info=None,
            slot~,
          ),
        )
      }
    }
  }
  let is_foreign_type = match self.get_local_slot(new_idx) {
    Some(slot) => slot.defining_scope_id != self.types.slot_scope_id
    None => false
  }
  if is_foreign_type {
    if !typesig_valid_in_interface(
        self.type_sig(new_idx, use_known=true),
        self.import_named_type_sigs(),
      ) {
      raise SectionParseError(10, "type not valid to be used as import")
    }
  } else if !valtype_valid_for_type_import_export(
      TypeIdx(new_idx),
      self.types.table,
      self.types.resource_ids,
      self.iface.import_named_types,
      Map([]),
    ) {
    raise SectionParseError(10, "type not valid to be used as import")
  }
  if (
      self.types.table[new_idx] is Some(InstanceType(_)) ||
      self.types.table[new_idx] is Some(InstanceTypeEmpty)
    ) &&
    !self.instancetype_idx_valid_in_interface(
      new_idx,
      match bound {
        Eq(src_idx) => src_idx
        SubResource => new_idx
      },
      self.iface.import_named_types,
      is_import=true,
      as_instance=false,
    ) {
    raise SectionParseError(10, "type not valid to be used as import")
  }
}

///|
fn ComponentScope::validate_imported_value(
  self : ComponentScope,
  name_opt : String?,
  bound : @component.ValueBound,
) -> Unit raise ComponentValidationError {
  let (val_sig, eq_id) = match bound {
    Type(vt) => {
      let is_foreign_vt = match vt {
        TypeIdx(vidx) =>
          match self.get_local_slot(vidx) {
            Some(slot) => slot.defining_scope_id != self.types.slot_scope_id
            None => false
          }
        Prim(_) => false
      }
      let vt_valid = if is_foreign_vt {
        typesig_valid_in_interface(
          self.valtype_sig(vt),
          self.import_named_type_sigs(),
        )
      } else {
        valtype_valid_in_interface(
          vt,
          self.types.table,
          self.types.resource_ids,
          self.iface.import_named_types,
          Map([]),
        )
      }
      if !vt_valid {
        raise SectionParseError(10, "value not valid to be used as import")
      }
      (Some(self.valtype_sig(vt)), self.alloc_value_eq_id())
    }
    Eq(v) =>
      (
        self.values.types.get(v).bind(s => s),
        self.values.eq_groups
        .get(v)
        .unwrap_or_else(() => self.alloc_value_eq_id()),
      )
  }
  self.values.types.push(val_sig)
  self.values.eq_groups.push(eq_id)
  if name_opt is Some(name) {
    self.iface.imports.set(name, Value(sig=val_sig, eq_id=Some(eq_id)))
  }
}

///|
fn ComponentScope::validate_imports(
  self : ComponentScope,
  imports : Array[@component.Import],
) -> Unit raise ComponentValidationError {
  for i in imports {
    validate_import_name(i.name, self.cfg)
    validate_name_attributes(
      10,
      importname_to_bytes(i.name),
      i.attributes,
      sort_of_externdesc(i.desc),
      self.cfg,
    )
    if self.is_root && i.desc is ComponentType(_) {
      raise SectionParseError(
        10, "root-level component imports are not supported",
      )
    }
    let name_opt = importname_to_string(i.name)
    if name_opt is Some(name) {
      let key = if self.cfg.wit_names { wit_conflict_key(name) } else { name }
      match self.iface.seen_imports.get(key) {
        Some(prev) =>
          if prev == name {
            raise DuplicateImportName(name)
          } else {
            raise SectionParseError(
              10,
              "import name `\{name}` conflicts with previous name `\{prev}`",
            )
          }
        None => self.iface.seen_imports.set(key, name)
      }
      if parse_bracket_resource_name(name) is Some(_) &&
        !(i.desc is FuncType(_)) {
        raise SectionParseError(10, "is not a func")
      }
    }
    validate_externdesc(
      i.desc,
      self.types.table,
      self.counts.core_type,
      value_bound=self.counts.value,
    )
    match i.desc {
      FuncType(tyidx) => self.validate_imported_func(name_opt, tyidx)
      CoreModuleType(tyidx) => {
        guard self.core.types[tyidx] is Some(Module(signature)) else {
          raise CoreTypeIndexNotModuleType(tyidx)
        }
        let mod_entry : CoreModuleIndexEntry = {
          definition: None,
          export_kinds: Some(signature.export_kinds),
          export_types: Some(signature.export_types),
          import_types: Some(signature.imports),
        }
        self.core.modules.push(mod_entry)
        if name_opt is Some(name) {
          self.iface.imports.set(name, CoreModule(mod_entry))
        }
      }
      InstanceType(tyidx) => self.validate_imported_instance(name_opt, tyidx)
      ComponentType(tyidx) => self.validate_imported_component(name_opt, tyidx)
      Type(bound) => self.validate_imported_type(name_opt, bound)
      Value(bound) => self.validate_imported_value(name_opt, bound)
    }
    count_import(i.desc, self.counts)
  }
}
