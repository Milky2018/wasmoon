///|
/// Component export section (Section 11) validation on `ComponentScope`.

///|
fn ComponentScope::exported_func_type(
  self : ComponentScope,
  e : @component.Export,
) -> @component.FuncType? {
  if e.desc is Some(FuncType(tyidx)) &&
    tyidx >= 0 &&
    tyidx < self.type_table.length() &&
    self.type_table[tyidx] is Some(FuncType(ft)) {
    return Some(ft)
  }
  if e.sortidx.idx >= 0 && e.sortidx.idx < self.func_types.length() {
    self.func_types[e.sortidx.idx]
  } else {
    None
  }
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
  let had = self.named_types.get(idx) is Some(_)
  if !had {
    self.named_types.set(idx, 1)
  }
  let valid = valtype_valid_for_type_import_export(
    TypeIdx(idx),
    self.type_table,
    self.resource_ids,
    self.named_types,
    Map([]),
  )
  if !had {
    self.named_types.remove(idx) |> ignore
  }
  if !valid {
    raise SectionParseError(11, "type not valid to be used as export")
  }
  if idx >= 0 &&
    idx < self.type_table.length() &&
    (
      self.type_table[idx] is Some(InstanceType(_)) ||
      self.type_table[idx] is Some(InstanceTypeEmpty)
    ) &&
    !instancetype_valid_for_use_as_interface(
      idx,
      self.type_table,
      self.type_outers,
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

  if entry.type_indices is Some(t_idxs) {
    for t in t_idxs {
      push_unique(t)
    }
  }
  if entry.exported_types is Some(map) {
    for (_, info) in map.iter() {
      if info is Existing(t) {
        push_unique(t)
      }
    }
  }
  if entry.type_signatures is Some(map) {
    for (_, sig) in map.iter() {
      if typeidx_of_typesig(sig, self.type_table, self.resource_ids) is Some(t) {
        push_unique(t)
      }
    }
  }
  exported_type_idxs
}

///|
fn ComponentScope::validate_exported_instance_interface(
  self : ComponentScope,
  inst_idx : Int32,
) -> Unit raise ComponentValidationError {
  if inst_idx < 0 || inst_idx >= self.counts.instance {
    return
  }
  let entry = self.instances
    .get(inst_idx)
    .unwrap_or_else(InstanceIndexEntry::unknown)
  let exported_type_idxs = self.collect_instance_exported_type_idxs(entry)
  let inst_named : Map[Int32, Int32] = Map([])
  for (k, v) in self.named_types.iter() {
    inst_named.set(k, v)
  }
  for t in exported_type_idxs {
    inst_named.set(t, 1)
  }
  for t in exported_type_idxs {
    if !valtype_valid_in_interface(
        TypeIdx(t),
        self.type_table,
        self.resource_ids,
        inst_named,
        Map([]),
      ) {
      raise SectionParseError(11, "instance not valid to be used as export")
    }
  }
  for t in exported_type_idxs {
    self.named_types.set(t, 1)
  }

  let named_sigs : Array[TypeSig] = []
  for (k, _) in inst_named.iter() {
    let sig = self.type_sig(k, use_known=true)
    if sig != Other && !typesig_contains(sig, named_sigs) {
      named_sigs.push(sig)
    }
  }
  if entry.type_signatures is Some(map) {
    for (_, sig) in map.iter() {
      if sig != Other && !typesig_contains(sig, named_sigs) {
        named_sigs.push(sig)
      }
    }
  }

  if entry.function_indices is Some(f_idxs) {
    for f in f_idxs {
      if f >= 0 &&
        f < self.func_types.length() &&
        self.func_types[f] is Some(ft) &&
        !functype_valid_in_interface(
          ft,
          self.type_table,
          self.resource_ids,
          inst_named,
        ) {
        raise SectionParseError(11, "instance not valid to be used as export")
      }
    }
    return
  }
  if entry.function_signatures is Some(map) {
    for (_, sig) in map.iter() {
      if !funcsig_valid_in_interface(sig, named_sigs) {
        raise SectionParseError(11, "instance not valid to be used as export")
      }
    }
    return
  }
  if entry.signature is Some(s) {
    for (_, sort) in s.exports.iter() {
      if sort is Func {
        raise SectionParseError(11, "instance not valid to be used as export")
      }
    }
  }
}

///|
fn ComponentScope::add_export_item_size(
  self : ComponentScope,
  sort : @component.Sort,
  idx : Int32,
) -> Unit {
  let delta = match sort {
    Instance => self.instances.get(idx).map(entry => entry.size).unwrap_or(1)
    Type =>
      if idx >= 0 && idx < self.type_sizes.length() {
        self.type_sizes[idx]
      } else {
        1
      }
    Component =>
      if idx >= 0 && idx < self.components.length() {
        self.components[idx].size
      } else {
        1
      }
    _ => 1
  }
  self.export_size = add_type_size(self.export_size, delta)
}

///|
fn ComponentScope::record_export_alias(
  self : ComponentScope,
  e : @component.Export,
  name_opt : String?,
  ascribed_resource_id : Int32?,
) -> Unit raise ComponentValidationError {
  if e.sortidx.sort is Type {
    let alias_idx = match ascribed_resource_id {
      Some(rid) =>
        self.push_type_slot(
          Some(ResourceType(-1, 0x7f, None, HostDefined)),
          resource_id=Some(rid),
        )
      None => self.clone_type_slot(e.sortidx.idx)
    }
    self.named_types.set(alias_idx, 1)
    if name_opt is Some(name) &&
      self.type_sig(alias_idx, use_known=true) is Resource(_) {
      self.export_resource_names.set(name, alias_idx)
    }
  } else {
    count_alias(e.sortidx.sort, self.counts)
    let idx = e.sortidx.idx
    match e.sortidx.sort {
      Func => {
        let ft = self.exported_func_type(e)
        let shape = self.exported_func_sig(e)
        self.func_types.push(ft)
        self.func_sig_shapes.push(shape)
      }
      Value => {
        let new_val_idx = self.counts.value - 1
        let val_sig = self.value_types.get(idx).bind(v => v)
        let eq_id = self.value_eq_groups
          .get(idx)
          .unwrap_or_else(() => self.alloc_value_eq_id())
        self.value_types.push(val_sig)
        self.value_eq_groups.push(eq_id)
        self.used_values.set(new_val_idx, true)
      }
      Instance => {
        let source = match
          name_opt.bind(n => self.sig.export_instances.get(n)) {
          Some(ascribed_entry) => ascribed_entry
          None =>
            self.instances.get(idx).unwrap_or_else(InstanceIndexEntry::unknown)
        }
        self.instances.push({ ..source, in_interface: true, })
      }
      Component =>
        self.components.push(
          self.components
          .get(idx)
          .unwrap_or_else(() => ComponentIndexEntry::unknown(1)),
        )
      Core(0x00) =>
        self.core_func_types.push(
          self.core_func_types.get(idx).bind(value => value),
        )
      Core(0x02) =>
        self.core_memory_types.push(
          self.core_memory_types.get(idx).bind(value => value),
        )
      Core(0x11) =>
        self.core_modules.push(
          self.core_modules
          .get(idx)
          .unwrap_or_else(CoreModuleIndexEntry::unknown),
        )
      Core(0x12) =>
        self.core_instances.push(
          self.core_instances
          .get(idx)
          .unwrap_or_else(CoreInstanceIndexEntry::unknown),
        )
      _ => ()
    }
  }
  let alias_delta = match e.sortidx.sort {
    Instance => self.instances.last().map(entry => entry.size).unwrap_or(1)
    Type => self.type_sizes.last().unwrap_or(1)
    Component => self.components.last().map(entry => entry.size).unwrap_or(1)
    _ => 1
  }
  self.export_size = add_type_size(self.export_size, alias_delta)
}

///|
fn ComponentScope::validate_exports(
  self : ComponentScope,
  exports : Array[@component.Export],
) -> Unit raise ComponentValidationError {
  for e in exports {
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
      self.export_size = add_type_size(self.export_size, name.length())
      let key = if self.cfg.wit_names { wit_conflict_key(name) } else { name }
      match self.seen_export_names.get(key) {
        Some(prev) =>
          if prev == name {
            raise DuplicateExportName(name)
          } else {
            raise SectionParseError(
              11,
              "export name `\{name}` conflicts with previous name `\{prev}`",
            )
          }
        None => self.seen_export_names.set(key, name)
      }
      self.sig.export_sorts.set(name, e.sortidx.sort)
      if parse_bracket_resource_name(name) is Some(_) &&
        !(e.sortidx.sort is Func) {
        raise SectionParseError(11, "is not a func")
      }
    }
    if self.is_root &&
      e.sortidx.sort is Func &&
      e.sortidx.idx < self.imported_funcs {
      raise ExportedImportedFunc(e.sortidx.idx)
    }
    self.check_sortidx(e.sortidx)
    if e.sortidx.sort is Value {
      self.consume_value(e.sortidx.idx, 11)
    }

    let mut ascribed_resource_id : Int32? = None
    if e.sortidx.sort is Type && e.desc is Some(Type(SubResource)) {
      if !(self.type_sig(e.sortidx.idx) is Resource(_)) {
        raise AscribedExportTypeIncompatible
      }
      ascribed_resource_id = Some(self.alloc_resource_id())
    }
    if e.sortidx.sort is Type && name_opt is Some(name) {
      let sig = match ascribed_resource_id {
        Some(rid) => TypeSig::Resource(rid)
        None => self.type_sig(e.sortidx.idx)
      }
      self.sig.export_type_sigs.set(name, sig)
    }
    if e.sortidx.sort is Func &&
      name_opt is Some(name) &&
      e.sortidx.idx >= 0 &&
      e.sortidx.idx < self.func_types.length() {
      if self.exported_func_type(e) is Some(ft) {
        let (def_types, def_rids, def_res_names) = match e.desc {
          Some(FuncType(tyidx)) =>
            match self.slot_scope.slots.get(tyidx) {
              Some(slot) if slot.defining_scope.id != self.slot_scope.id =>
                (
                  slot.defining_scope.slots.map(s => s.td),
                  slot.defining_scope.slots.map(s => s.resource_id),
                  Map([]),
                )
              _ =>
                (self.type_table, self.resource_ids, self.export_resource_names)
            }
          _ => (self.type_table, self.resource_ids, self.export_resource_names)
        }
        validate_bracketed_func_name(
          11, name, ft, def_types, def_rids, def_res_names,
        )
      }
      if self.exported_func_sig(e) is Some(sig) {
        self.sig.export_func_sigs.set(name, sig)
      }
    }
    if e.sortidx.sort is Value &&
      name_opt is Some(name) &&
      self.value_types.get(e.sortidx.idx).bind(v => v) is Some(val_sig) {
      self.sig.export_value_sigs.set(name, val_sig)
    }
    if e.sortidx.sort is Instance &&
      name_opt is Some(name) &&
      self.instances.get(e.sortidx.idx) is Some(entry) {
      if entry.signature is Some(sig) {
        self.sig.export_instance_sigs.set(name, sig)
      }
      if entry.type_signatures is Some(map) {
        self.sig.export_instance_type_sigs.set(name, map)
      }
      if entry.function_signatures is Some(map) {
        self.sig.export_instance_func_sigs.set(name, map)
      }
      self.sig.export_instances.set(name, { ..entry, in_interface: true, })
    }

    match e.sortidx.sort {
      Type => self.validate_exported_type_interface(e.sortidx.idx)
      Func =>
        if e.sortidx.idx >= 0 &&
          e.sortidx.idx < self.func_types.length() &&
          self.exported_func_type(e) is Some(ft) {
          let (def_types, def_rids, def_named) = match e.desc {
            Some(FuncType(tyidx)) =>
              match self.slot_scope.slots.get(tyidx) {
                Some(slot) if slot.defining_scope.id != self.slot_scope.id =>
                  (
                    slot.defining_scope.slots.map(s => s.td),
                    slot.defining_scope.slots.map(s => s.resource_id),
                    Map([]),
                  )
                _ => (self.type_table, self.resource_ids, self.named_types)
              }
            _ => (self.type_table, self.resource_ids, self.named_types)
          }
          if !functype_valid_in_interface(ft, def_types, def_rids, def_named) {
            raise SectionParseError(11, "func not valid to be used as export")
          }
        }
      Instance => self.validate_exported_instance_interface(e.sortidx.idx)
      _ => ()
    }

    self.add_export_item_size(e.sortidx.sort, e.sortidx.idx)
    if e.desc is Some(d) {
      validate_externdesc(
        d,
        self.type_table,
        self.counts.core_type,
        value_bound=self.counts.value,
      )
    }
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
        if actual_sig != Other &&
          expected_sig != Other &&
          actual_sig != expected_sig {
          raise AscribedExportTypeIncompatible
        }
      }
      (Instance, Some(InstanceType(tyidx))) =>
        if tyidx >= 0 && tyidx < self.type_table.length() {
          let expected = instancetype_sig_of_global_idx(
            tyidx,
            self.type_table,
            Map([]),
            outer_types=self.outer_types_for_typeidx(tyidx),
          )
          let actual = self.instances
            .get(e.sortidx.idx)
            .bind(entry => entry.signature)
          check_instance_subtype(actual, expected)
          if name_opt is Some(name) {
            self.sig.export_instance_sigs.set(name, expected)
            let extracted = match self.type_table[tyidx] {
              Some(InstanceType(decls)) =>
                self.extract_instance_decls_at(tyidx, decls)
              _ => ExtractedInstanceDecls::empty()
            }
            if extracted.type_sigs is Some(ts) {
              self.sig.export_instance_type_sigs.set(name, ts)
            } else {
              ignore(self.sig.export_instance_type_sigs.remove(name))
            }
            if extracted.func_sigs is Some(fs) {
              self.sig.export_instance_func_sigs.set(name, fs)
            } else {
              ignore(self.sig.export_instance_func_sigs.remove(name))
            }
            self.sig.export_instances.set(name, {
              ..InstanceIndexEntry::unknown(),
              signature: Some(expected),
              exported_types: extracted.exported_types,
              type_signatures: extracted.type_sigs,
              function_signatures: extracted.func_sigs,
              value_signatures: extracted.value_sigs,
              nested_type_signatures: extracted.nested_type_sigs,
              nested_function_signatures: extracted.nested_func_sigs,
              nested_instances: extracted.nested_instances,
              in_interface: true,
            })
          }
        } else {
          raise AscribedExportTypeIncompatible
        }
      (Value, Some(Value(bound))) => {
        let expected_sig = match bound {
          Type(vt) => {
            if !valtype_valid_in_interface(
                vt,
                self.type_table,
                self.resource_ids,
                self.named_types,
                Map([]),
              ) {
              raise SectionParseError(
                11, "value not valid to be used as export",
              )
            }
            Some(self.valtype_sig(vt))
          }
          Eq(eq_idx) => {
            if self.value_eq_groups.get(e.sortidx.idx) !=
              self.value_eq_groups.get(eq_idx) {
              raise AscribedExportTypeIncompatible
            }
            self.value_types.get(eq_idx).bind(v => v)
          }
        }
        let actual_sig = self.value_types.get(e.sortidx.idx).bind(v => v)
        if (actual_sig, expected_sig) is (Some(actual), Some(expected)) &&
          actual != Other &&
          expected != Other &&
          actual != expected {
          raise AscribedExportTypeIncompatible
        }
        if name_opt is Some(name) && expected_sig is Some(expected) {
          self.sig.export_value_sigs.set(name, expected)
        }
      }
      (_, Some(d)) =>
        if sort_of_externdesc(d) != e.sortidx.sort {
          raise AscribedExportTypeIncompatible
        }
      _ => ()
    }

    self.record_export_alias(e, name_opt, ascribed_resource_id)
  }
}
