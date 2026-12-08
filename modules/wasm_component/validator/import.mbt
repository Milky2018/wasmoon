///|
/// Component import section (Section 10) validation on `ComponentScope`.

///|
fn ComponentScope::validate_imported_func(
  self : ComponentScope,
  name_opt : String?,
  tyidx : Int32,
) -> Unit raise ComponentValidationError {
  match self.type_table[tyidx] {
    Some(FuncType(ft)) => {
      let sig = self
        .func_sig_of_typeidx(tyidx)
        .unwrap_or_else(() => self.func_sig(ft))
      let (def_types, def_rids, def_named, def_res_names) = match
        self.get_local_slot(tyidx) {
        Some(slot) if slot.defining_scope_id != self.slot_scope_id => {
          let (dts, drs) = self.defining_types_and_rids(slot)
          (dts, drs, Map([]), Map([]))
        }
        _ =>
          (
            self.type_table,
            self.resource_ids,
            self.import_named_types,
            self.import_resource_names,
          )
      }
      if name_opt is Some(name) {
        validate_bracketed_func_name(
          10, name, ft, def_types, def_rids, def_res_names,
        )
      }
      if !functype_valid_in_interface(ft, def_types, def_rids, def_named) {
        raise SectionParseError(10, "func not valid to be used as import")
      }
      self.func_types.push(Some(ft))
      self.func_sig_shapes.push(Some(sig))
      if name_opt is Some(name) {
        self.sig.import_func_sigs.set(name, sig)
      }
    }
    _ => {
      self.func_types.push(None)
      self.func_sig_shapes.push(None)
    }
  }
  self.imported_funcs += 1
}

///|
fn ComponentScope::extract_instance_decls_at(
  self : ComponentScope,
  tyidx : Int32,
  decls : Array[@component.InstanceDecl],
) -> ExtractedInstanceDecls {
  let outer_frame_ids = self.slot_frame_ids_for_typeidx(tyidx)
  extract_instancetype_decls(
    decls,
    outer_frame_ids,
    self.slot_arena,
    () => self.alloc_resource_id(),
    () => self.alloc_value_eq_id(),
    SlotSigResolver::new(self.slot_arena),
    self.type_table,
    self.type_outers,
    global_resource_ids=self.resource_ids,
    core_type_outers=self.core_type_outers_for_typeidx(tyidx),
  )
}

///|
fn ComponentScope::validate_imported_instance(
  self : ComponentScope,
  name_opt : String?,
  tyidx : Int32,
) -> Unit raise ComponentValidationError {
  let mut instance_signature = None
  let mut extracted = ExtractedInstanceDecls::empty()
  if self.type_table[tyidx] is Some(td) {
    let sig = instancetype_sig_of_typedef(
      td,
      self.type_table,
      Map([]),
      outer_types=self.outer_types_for_typeidx(tyidx),
    )
    instance_signature = Some(sig)
    if name_opt is Some(name) {
      self.sig.import_instance_sigs.set(name, sig)
    }
    if td is InstanceType(decls) {
      extracted = self.extract_instance_decls_at(tyidx, decls)
      if name_opt is Some(name) && extracted.resource_exports is Some(res) {
        self.sig.import_instance_resource_exports.set(name, res)
      }
    }
    if !instancetype_valid_for_use_as_interface(
        tyidx,
        self.type_table,
        self.type_outers,
      ) {
      raise SectionParseError(10, "instance not valid to be used as import")
    }
  }
  let entry : InstanceIndexEntry = {
    ..InstanceIndexEntry::unknown(),
    signature: instance_signature,
    exported_types: extracted.exported_types,
    type_signatures: extracted.type_sigs,
    function_signatures: extracted.func_sigs,
    value_signatures: extracted.value_sigs,
    value_eq_ids: extracted.value_eq_ids,
    exported_components: extracted.exported_components,
    exported_core_modules: extracted.exported_core_modules,
    nested_type_signatures: extracted.nested_type_sigs,
    nested_function_signatures: extracted.nested_func_sigs,
    nested_instances: extracted.nested_instances,
    in_interface: true,
  }
  if name_opt is Some(name) {
    self.sig.import_instances.set(name, entry)
  }
  self.instances.push(entry)
}

///|
fn ComponentScope::component_entry_of_typeidx(
  self : ComponentScope,
  tyidx : Int32,
  size~ : Int32 = 1,
) -> ComponentIndexEntry raise ComponentValidationError {
  let entry = ComponentIndexEntry::unknown(size)
  if self.type_table.get(tyidx) is Some(Some(ComponentType(decls))) {
    let core_type_outers = self.core_type_outers_for_typeidx(tyidx)
    let (import_sorts, import_instances, export_sorts, export_instances) = componenttype_signature_of_decls(
      decls,
      self.type_table,
      outer_types=self.outer_types_for_typeidx(tyidx),
    )
    let signatures = componenttype_signatures_of_decls(
      decls,
      self.type_table,
      self.resource_ids,
      arena=self.slot_arena,
      outer_frame_ids=self.slot_frame_ids_for_typeidx(tyidx),
      core_type_outers~,
      alloc_rid_opt=Some(() => self.alloc_resource_id()),
    )
    let core_requirements = componenttype_import_core_modules(
      decls,
      core_type_outers~,
    )
    {
      ..entry,
      import_sorts: Some(import_sorts),
      import_instance_sigs: Some(import_instances),
      import_instances: Some(signatures.import_instances),
      import_components: Some(signatures.import_components),
      import_func_sigs: Some(signatures.import_functions),
      import_value_sigs: Some(signatures.import_values),
      import_value_eq_groups: Some(signatures.import_value_eq_groups),
      import_instance_resource_exports: Some(
        signatures.import_instance_resource_exports,
      ),
      import_core_modules: Some(core_requirements),
      import_type_bounds: Some(signatures.import_bounds),
      import_type_sigs: Some(signatures.import_types),
      export_sorts: Some(export_sorts),
      export_instance_sigs: Some(export_instances),
      export_instance_type_sigs: Some(signatures.export_instance_types),
      export_instance_func_sigs: Some(signatures.export_instance_functions),
      export_instances: Some(signatures.export_instances),
      export_components: Some(signatures.export_components),
      export_core_modules: Some(signatures.export_core_modules),
      export_type_sigs: Some(signatures.export_types),
      export_subresources: Some(signatures.export_subresources),
      export_func_sigs: Some(signatures.export_functions),
      export_value_sigs: Some(signatures.export_values),
      export_value_eq_groups: Some(signatures.export_value_eq_groups),
    }
  } else {
    entry
  }
}

///|
fn ComponentScope::validate_imported_component(
  self : ComponentScope,
  name_opt : String?,
  tyidx : Int32,
) -> Unit raise ComponentValidationError {
  let entry = self.component_entry_of_typeidx(tyidx)
  if name_opt is Some(name) {
    self.sig.import_components.set(name, entry)
  }
  self.components.push(entry)
}

///|
fn ComponentScope::validate_imported_type(
  self : ComponentScope,
  name_opt : String?,
  bound : @component.TypeBound,
) -> Unit raise ComponentValidationError {
  let new_idx = match bound {
    Eq(tyidx) => self.clone_type_slot(tyidx)
    SubResource => {
      let rid = self.alloc_resource_id()
      self.push_type_slot(
        Some(ResourceType(-1, 0x7f, None, HostDefined)),
        resource_id=Some(rid),
      )
    }
  }
  self.named_types.set(new_idx, 1)
  self.import_named_types.set(new_idx, 1)
  if name_opt is Some(name) {
    match bound {
      Eq(tyidx) => {
        self.sig.import_type_bounds.set(name, Eq(tyidx))
        self.sig.import_type_sigs.set(name, self.type_sig(tyidx))
      }
      SubResource => {
        self.import_resource_names.set(name, new_idx)
        self.sig.import_type_bounds.set(name, SubResource)
        self.sig.import_type_sigs.set(name, self.type_sig(new_idx))
      }
    }
  }
  if !valtype_valid_for_type_import_export(
      TypeIdx(new_idx),
      self.type_table,
      self.resource_ids,
      self.import_named_types,
      Map([]),
    ) {
    raise SectionParseError(10, "type not valid to be used as import")
  }
  if (
      self.type_table[new_idx] is Some(InstanceType(_)) ||
      self.type_table[new_idx] is Some(InstanceTypeEmpty)
    ) &&
    !instancetype_valid_for_use_as_interface(
      new_idx,
      self.type_table,
      self.type_outers,
    ) {
    raise SectionParseError(10, "type not valid to be used as import")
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
      match self.seen_import_names.get(key) {
        Some(prev) =>
          if prev == name {
            raise DuplicateImportName(name)
          } else {
            raise SectionParseError(
              10,
              "import name `\{name}` conflicts with previous name `\{prev}`",
            )
          }
        None => self.seen_import_names.set(key, name)
      }
      self.sig.import_sorts.set(name, sort_of_externdesc(i.desc))
      if parse_bracket_resource_name(name) is Some(_) &&
        !(i.desc is FuncType(_)) {
        raise SectionParseError(10, "is not a func")
      }
    }
    validate_externdesc(
      i.desc,
      self.type_table,
      self.counts.core_type,
      value_bound=self.counts.value,
    )
    match i.desc {
      FuncType(tyidx) => self.validate_imported_func(name_opt, tyidx)
      CoreModuleType(tyidx) => {
        guard self.core_types[tyidx] is Some(signature) else {
          raise CoreTypeIndexNotModuleType(tyidx)
        }
        self.core_modules.push({
          definition: None,
          export_kinds: Some(signature.export_kinds),
          export_types: Some(signature.export_types),
          import_types: Some(signature.imports),
        })
        if name_opt is Some(name) {
          self.sig.import_core_modules.set(name, signature.requirement())
        }
      }
      InstanceType(tyidx) => self.validate_imported_instance(name_opt, tyidx)
      ComponentType(tyidx) => self.validate_imported_component(name_opt, tyidx)
      Type(bound) => self.validate_imported_type(name_opt, bound)
      Value(bound) => {
        let (val_sig, eq_id) = match bound {
          Type(vt) => {
            if !valtype_valid_in_interface(
                vt,
                self.type_table,
                self.resource_ids,
                self.import_named_types,
                Map([]),
              ) {
              raise SectionParseError(
                10, "value not valid to be used as import",
              )
            }
            (Some(self.valtype_sig(vt)), self.alloc_value_eq_id())
          }
          Eq(v) =>
            (
              self.value_types.get(v).bind(s => s),
              self.value_eq_groups
              .get(v)
              .unwrap_or_else(() => self.alloc_value_eq_id()),
            )
        }
        self.value_types.push(val_sig)
        self.value_eq_groups.push(eq_id)
        if name_opt is Some(name) {
          self.sig.import_value_eq_groups.set(name, eq_id)
          if val_sig is Some(sig) {
            self.sig.import_value_sigs.set(name, sig)
          }
        }
      }
    }
    count_import(i.desc, self.counts)
  }
}
