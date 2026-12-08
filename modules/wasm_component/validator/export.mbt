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
fn check_instance_entry_ascription_members(
  actual : InstanceIndexEntry,
  expected : InstanceIndexEntry,
  rid_subst : Map[Int32, Int32],
  eq_group_mapping : Map[Int32, Int32],
  next_fallback_id : Ref[Int32],
) -> Unit raise ComponentValidationError {
  if expected.type_signatures is Some(exp_tmap) {
    for (tname, exp_tsig0) in exp_tmap.iter() {
      let exp_tsig = type_sig_subst_resources(exp_tsig0, rid_subst)
      match actual.type_signatures.bind(m => m.get(tname)) {
        Some(act_tsig) =>
          if exp_tsig != Other && act_tsig != Other && act_tsig != exp_tsig {
            raise AscribedExportTypeIncompatible
          }
        None =>
          if actual.exported_types is Some(_) {
            raise AscribedExportTypeIncompatible
          }
      }
    }
  }
  if expected.function_signatures is Some(exp_fmap) &&
    actual.function_signatures is Some(act_fmap) {
    for (fname, exp_fsig0) in exp_fmap.iter() {
      let exp_fsig = funcsig_subst_resources(exp_fsig0, rid_subst)
      if act_fmap.get(fname) is Some(act_fsig) && act_fsig != exp_fsig {
        raise AscribedExportTypeIncompatible
      }
    }
  }
  if expected.value_signatures is Some(exp_vmap) &&
    actual.value_signatures is Some(act_vmap) {
    for (vname, exp_vsig0) in exp_vmap.iter() {
      let exp_vsig = type_sig_subst_resources(exp_vsig0, rid_subst)
      if act_vmap.get(vname) is Some(act_vsig) &&
        exp_vsig != Other &&
        act_vsig != Other &&
        act_vsig != exp_vsig {
        raise AscribedExportTypeIncompatible
      }
    }
  }
  if expected.value_eq_ids is Some(exp_eq_map) {
    for (vname, exp_eq_id) in exp_eq_map.iter() {
      let act_eq_id = match actual.value_eq_ids.bind(m => m.get(vname)) {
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
    }
  }
  if expected.nested_instances is Some(exp_nested) &&
    actual.nested_instances is Some(act_nested) {
    for (sub_name, exp_sub) in exp_nested.iter() {
      if act_nested.get(sub_name) is Some(act_sub) {
        check_instance_entry_ascription_members(
          act_sub, exp_sub, rid_subst, eq_group_mapping, next_fallback_id,
        )
      }
    }
  }
}

///|
fn collect_exported_instance_resource_ascription_subst(
  actual : InstanceIndexEntry?,
  expected : InstanceIndexEntry,
  rid_subst : Map[Int32, Int32],
) -> Unit raise ComponentValidationError {
  if expected.exported_types is Some(exp_tmap) {
    let act_tsigs = actual.bind(e => e.type_signatures)
    for (tname, exp_info) in exp_tmap.iter() {
      guard exp_info is Resource(exp_rid) else { continue }
      match act_tsigs.bind(m => m.get(tname)) {
        Some(Resource(act_rid)) => rid_subst.set(exp_rid, act_rid)
        Some(_) => raise AscribedExportTypeIncompatible
        None => ()
      }
    }
  }
  if expected.nested_instances is Some(exp_nested) {
    for (sub_name, exp_sub) in exp_nested.iter() {
      let act_sub = actual
        .bind(e => e.nested_instances)
        .bind(m => m.get(sub_name))
      collect_exported_instance_resource_ascription_subst(
        act_sub, exp_sub, rid_subst,
      )
    }
  }
}

///|
fn check_core_module_ascription_compatible(
  actual : CoreModuleIndexEntry,
  expected : CoreModuleTypeSignature,
) -> Unit raise ComponentValidationError {
  if actual.export_kinds is Some(act_kinds) {
    for (ename, exp_kind) in expected.export_kinds.iter() {
      match act_kinds.get(ename) {
        Some(act_kind) =>
          if act_kind != exp_kind {
            raise AscribedExportTypeIncompatible
          }
        None => raise AscribedExportTypeIncompatible
      }
    }
  }
  if actual.export_types is Some(act_types) {
    for (ename, exp_ty) in expected.export_types.iter() {
      if act_types.get(ename) is Some(act_ty) &&
        !core_import_compatible(exp_ty, act_ty) {
        raise AscribedExportTypeIncompatible
      }
    }
  }
  if actual.import_signature() is Some(act_imports) {
    let exp_imports = core_module_import_sig_of_type(expected.imports)
    for (ikey, act_ty) in act_imports.iter() {
      match exp_imports.get(ikey) {
        Some(exp_ty) =>
          if !core_import_compatible(act_ty, exp_ty) {
            raise AscribedExportTypeIncompatible
          }
        None => raise AscribedExportTypeIncompatible
      }
    }
  }
}

///|
fn check_instance_sort_ascription_compatible(
  actual : InstanceSig?,
  expected : InstanceSig,
) -> Unit raise ComponentValidationError {
  if actual is Some(sig) {
    for (name, expected_sort) in expected.exports.iter() {
      match sig.exports.get(name) {
        Some(actual_sort) =>
          if actual_sort != expected_sort {
            raise AscribedExportTypeIncompatible
          } else if expected.nested.get(name) is Some(expected_child) &&
            sig.nested.get(name) is Some(actual_child) {
            check_instance_sort_ascription_compatible(
              Some(actual_child),
              expected_child,
            )
          }
        None => raise AscribedExportTypeIncompatible
      }
    }
  }
}

///|
fn check_component_ascription_compatible(
  actual : ComponentIndexEntry,
  expected : ComponentIndexEntry,
  expected_decls : Array[@component.ComponentDecl],
) -> Unit raise ComponentValidationError {
  let rid_subst : Map[Int32, Int32] = Map([])
  // Contravariant imports: every import required by `actual` must be supplied
  // by `expected` with compatible sort and signature.
  if actual.import_sorts is Some(act_imp_sorts) {
    guard expected.import_sorts is Some(exp_imp_sorts) else {
      if !act_imp_sorts.is_empty() {
        raise AscribedExportTypeIncompatible
      }
      return
    }
    for (iname, act_sort) in act_imp_sorts.iter() {
      match exp_imp_sorts.get(iname) {
        Some(exp_sort) =>
          if exp_sort != act_sort {
            raise AscribedExportTypeIncompatible
          }
        None => raise AscribedExportTypeIncompatible
      }
    }
  }
  if (actual.import_type_bounds, actual.import_type_sigs)
    is (Some(act_bounds), Some(act_tsigs)) {
    let exp_bounds = expected.import_type_bounds.unwrap_or_else(() => Map([]))
    let exp_tsigs = expected.import_type_sigs.unwrap_or_else(() => Map([]))
    for (iname, act_bound) in act_bounds.iter() {
      match act_bound {
        SubResource =>
          match exp_tsigs.get(iname) {
            Some(Resource(exp_rid)) =>
              if act_tsigs.get(iname) is Some(Resource(act_rid)) {
                rid_subst.set(exp_rid, act_rid)
              }
            Some(_) => raise AscribedExportTypeIncompatible
            None => ()
          }
        Eq(_) =>
          if exp_bounds.get(iname) is Some(SubResource) {
            raise AscribedExportTypeIncompatible
          }
      }
    }
  }
  if actual.import_instances is Some(act_insts) &&
    expected.import_instances is Some(exp_insts) {
    for (iname, act_inst) in act_insts.iter() {
      if exp_insts.get(iname) is Some(exp_inst) {
        collect_exported_instance_resource_ascription_subst(
          Some(exp_inst),
          act_inst,
          Map([]),
        )
        check_instance_sort_ascription_compatible(
          exp_inst.signature,
          act_inst.signature.unwrap_or_else(() => InstanceSig()),
        )
      }
    }
  }
  // Collect existential resource bindings from `expected`'s exports (`SubResource`).
  let exp_subresource_exports : Map[String, Bool] = Map([])
  for decl in expected_decls {
    if decl is Export(ename, _, Type(SubResource)) {
      exp_subresource_exports.set(ename, true)
    }
  }
  if expected.export_type_sigs is Some(exp_tsigs) &&
    actual.export_type_sigs is Some(act_tsigs) {
    for (ename, exp_sig) in exp_tsigs.iter() {
      if exp_subresource_exports.get(ename) == Some(true) &&
        exp_sig is Resource(exp_rid) {
        match act_tsigs.get(ename) {
          Some(Resource(act_rid)) => rid_subst.set(exp_rid, act_rid)
          Some(_) => raise AscribedExportTypeIncompatible
          None => ()
        }
      }
    }
  }
  if expected.export_instances is Some(exp_insts) {
    for (ename, exp_inst) in exp_insts.iter() {
      let act_inst = actual.export_instances.bind(m => m.get(ename))
      collect_exported_instance_resource_ascription_subst(
        act_inst, exp_inst, rid_subst,
      )
    }
  }
  // Finish contravariant import member checks.
  let imp_eq_mapping : Map[Int32, Int32] = Map([])
  let imp_fallback : Ref[Int32] = Ref(-1)
  if actual.import_type_bounds is Some(act_bounds) &&
    actual.import_type_sigs is Some(act_tsigs) &&
    expected.import_type_sigs is Some(exp_tsigs) {
    for (iname, act_bound) in act_bounds.iter() {
      if act_bound is Eq(_) &&
        act_tsigs.get(iname) is Some(act_sig) &&
        exp_tsigs.get(iname) is Some(exp_sig0) {
        let exp_sig = type_sig_subst_resources(exp_sig0, rid_subst)
        if act_sig != Other && exp_sig != Other && act_sig != exp_sig {
          raise AscribedExportTypeIncompatible
        }
      }
    }
  }
  if actual.import_func_sigs is Some(act_fsigs) &&
    expected.import_func_sigs is Some(exp_fsigs) {
    for (iname, act_fsig) in act_fsigs.iter() {
      if exp_fsigs.get(iname) is Some(exp_fsig0) {
        let exp_fsig = funcsig_subst_resources(exp_fsig0, rid_subst)
        if act_fsig != exp_fsig {
          raise AscribedExportTypeIncompatible
        }
      }
    }
  }
  if actual.import_value_sigs is Some(act_vsigs) &&
    expected.import_value_sigs is Some(exp_vsigs) {
    for (iname, act_vsig) in act_vsigs.iter() {
      if exp_vsigs.get(iname) is Some(exp_vsig0) {
        let exp_vsig = type_sig_subst_resources(exp_vsig0, rid_subst)
        if act_vsig != Other && exp_vsig != Other && act_vsig != exp_vsig {
          raise AscribedExportTypeIncompatible
        }
      }
    }
  }
  if actual.import_value_eq_groups is Some(act_eq_map) {
    for (iname, act_eq_id) in act_eq_map.iter() {
      let exp_eq_id = match
        expected.import_value_eq_groups.bind(m => m.get(iname)) {
        Some(id) => id
        None => {
          let id = imp_fallback.val
          imp_fallback.val -= 1
          id
        }
      }
      match imp_eq_mapping.get(act_eq_id) {
        None => imp_eq_mapping.set(act_eq_id, exp_eq_id)
        Some(prev) =>
          if prev != exp_eq_id {
            raise AscribedExportTypeIncompatible
          }
      }
    }
  }
  if actual.import_instances is Some(act_insts) &&
    expected.import_instances is Some(exp_insts) {
    let act_to_exp_subst : Map[Int32, Int32] = Map([])
    for (iname, act_inst) in act_insts.iter() {
      if exp_insts.get(iname) is Some(exp_inst) {
        collect_exported_instance_resource_ascription_subst(
          Some(exp_inst),
          act_inst,
          act_to_exp_subst,
        )
        let mapped_exp_inst = exp_inst
        check_instance_entry_ascription_members(
          mapped_exp_inst, act_inst, act_to_exp_subst, imp_eq_mapping, imp_fallback,
        )
      }
    }
  }
  if actual.import_core_modules is Some(act_mods) &&
    expected.import_core_modules is Some(exp_mods) {
    for (iname, act_req) in act_mods.iter() {
      if exp_mods.get(iname) is Some(exp_req) {
        for (ename, act_kind) in act_req.exports.iter() {
          if exp_req.exports.get(ename) != Some(act_kind) {
            raise AscribedExportTypeIncompatible
          }
        }
        for (ikey, exp_ty) in exp_req.imports.iter() {
          match act_req.imports.get(ikey) {
            Some(act_ty) =>
              if !core_import_compatible(exp_ty, act_ty) {
                raise AscribedExportTypeIncompatible
              }
            None => raise AscribedExportTypeIncompatible
          }
        }
      }
    }
  }

  // Covariant exports: every export in `expected` must exist in `actual`.
  if expected.export_sorts is Some(exp_exp_sorts) {
    guard actual.export_sorts is Some(act_exp_sorts) else {
      if !exp_exp_sorts.is_empty() {
        raise AscribedExportTypeIncompatible
      }
      return
    }
    for (ename, exp_sort) in exp_exp_sorts.iter() {
      match act_exp_sorts.get(ename) {
        Some(act_sort) =>
          if act_sort != exp_sort {
            raise AscribedExportTypeIncompatible
          }
        None => raise AscribedExportTypeIncompatible
      }
    }
  }
  if expected.export_type_sigs is Some(exp_tsigs) &&
    actual.export_type_sigs is Some(act_tsigs) {
    for (ename, exp_sig0) in exp_tsigs.iter() {
      let exp_sig = type_sig_subst_resources(exp_sig0, rid_subst)
      if act_tsigs.get(ename) is Some(act_sig) &&
        exp_sig != Other &&
        act_sig != Other &&
        act_sig != exp_sig {
        raise AscribedExportTypeIncompatible
      }
    }
  }
  if expected.export_func_sigs is Some(exp_fsigs) &&
    actual.export_func_sigs is Some(act_fsigs) {
    for (ename, exp_fsig0) in exp_fsigs.iter() {
      let exp_fsig = funcsig_subst_resources(exp_fsig0, rid_subst)
      if act_fsigs.get(ename) is Some(act_fsig) && act_fsig != exp_fsig {
        raise AscribedExportTypeIncompatible
      }
    }
  }
  let exp_eq_mapping : Map[Int32, Int32] = Map([])
  let exp_fallback : Ref[Int32] = Ref(-1)
  if expected.export_value_sigs is Some(exp_vsigs) &&
    actual.export_value_sigs is Some(act_vsigs) {
    for (ename, exp_vsig0) in exp_vsigs.iter() {
      let exp_vsig = type_sig_subst_resources(exp_vsig0, rid_subst)
      if act_vsigs.get(ename) is Some(act_vsig) &&
        exp_vsig != Other &&
        act_vsig != Other &&
        act_vsig != exp_vsig {
        raise AscribedExportTypeIncompatible
      }
    }
  }
  if expected.export_value_eq_groups is Some(exp_eq_map) {
    for (ename, exp_eq_id) in exp_eq_map.iter() {
      let act_eq_id = match
        actual.export_value_eq_groups.bind(m => m.get(ename)) {
        Some(id) => id
        None => {
          let id = exp_fallback.val
          exp_fallback.val -= 1
          id
        }
      }
      match exp_eq_mapping.get(exp_eq_id) {
        None => exp_eq_mapping.set(exp_eq_id, act_eq_id)
        Some(prev) =>
          if prev != act_eq_id {
            raise AscribedExportTypeIncompatible
          }
      }
    }
  }
  if expected.export_instances is Some(exp_insts) {
    for (ename, exp_inst) in exp_insts.iter() {
      if exp_inst.signature is Some(exp_inst_sig) {
        let act_inst_sig = match
          actual.export_instances.bind(m => m.get(ename)).bind(i => i.signature) {
          Some(s) => Some(s)
          None => actual.export_instance_sigs.bind(m => m.get(ename))
        }
        check_instance_sort_ascription_compatible(act_inst_sig, exp_inst_sig)
      }
      if actual.export_instances.bind(m => m.get(ename)) is Some(act_inst) {
        check_instance_entry_ascription_members(
          act_inst, exp_inst, rid_subst, exp_eq_mapping, exp_fallback,
        )
      }
    }
  }
}

///|
fn ComponentScope::record_export_alias(
  self : ComponentScope,
  e : @component.Export,
  name_opt : String?,
  ascribed_resource_id : Int32?,
  exported_value_eq_id : Int32?,
  ascribed_component_entry : ComponentIndexEntry?,
  ascribed_core_module_entry : CoreModuleIndexEntry?,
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
        let eq_id = exported_value_eq_id.unwrap_or_else(() => {
          self.value_eq_groups
          .get(idx)
          .unwrap_or_else(() => self.alloc_value_eq_id())
        })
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
          ascribed_component_entry.unwrap_or_else(() => {
            self.components
            .get(idx)
            .unwrap_or_else(() => ComponentIndexEntry::unknown(1))
          }),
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
          ascribed_core_module_entry.unwrap_or_else(() => {
            self.core_modules
            .get(idx)
            .unwrap_or_else(CoreModuleIndexEntry::unknown)
          }),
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
    if e.desc is Some(d) {
      validate_externdesc(
        d,
        self.type_table,
        self.counts.core_type,
        value_bound=self.counts.value,
      )
      if sort_of_externdesc(d) != e.sortidx.sort {
        raise AscribedExportTypeIncompatible
      }
    }

    let mut ascribed_resource_id : Int32? = None
    let mut exported_value_eq_id : Int32? = None
    let mut ascribed_component_entry : ComponentIndexEntry? = None
    let mut ascribed_core_module_entry : CoreModuleIndexEntry? = None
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
            match self.get_local_slot(tyidx) {
              Some(slot) if slot.defining_scope_id != self.slot_scope_id => {
                let (dts, drs) = self.defining_types_and_rids(slot)
                (dts, drs, Map([]))
              }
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
    if e.sortidx.sort is Value {
      let eq_id = match e.desc {
        Some(Value(Type(_))) => self.alloc_value_eq_id()
        _ =>
          self.value_eq_groups
          .get(e.sortidx.idx)
          .unwrap_or_else(() => self.alloc_value_eq_id())
      }
      exported_value_eq_id = Some(eq_id)
      if name_opt is Some(name) {
        self.sig.export_value_eq_groups.set(name, eq_id)
        if self.value_types.get(e.sortidx.idx).bind(v => v) is Some(val_sig) {
          self.sig.export_value_sigs.set(name, val_sig)
        }
      }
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
              match self.get_local_slot(tyidx) {
                Some(slot) if slot.defining_scope_id != self.slot_scope_id => {
                  let (dts, drs) = self.defining_types_and_rids(slot)
                  (dts, drs, Map([]))
                }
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
          let actual_entry_opt = self.instances.get(e.sortidx.idx)
          let actual = actual_entry_opt.bind(entry => entry.signature)
          check_instance_subtype(actual, expected)
          let extracted = match self.type_table[tyidx] {
            Some(InstanceType(decls)) =>
              self.extract_instance_decls_at(tyidx, decls)
            _ => ExtractedInstanceDecls::empty()
          }
          let expected_entry : InstanceIndexEntry = {
            ..InstanceIndexEntry::unknown(),
            size: actual_entry_opt.map(entry => entry.size).unwrap_or(1),
            signature: Some(expected),
            exported_types: extracted.exported_types,
            type_signatures: extracted.type_sigs,
            function_signatures: extracted.func_sigs,
            value_signatures: extracted.value_sigs,
            value_eq_ids: extracted.value_eq_ids,
            nested_type_signatures: extracted.nested_type_sigs,
            nested_function_signatures: extracted.nested_func_sigs,
            nested_instances: extracted.nested_instances,
            in_interface: true,
          }
          if actual_entry_opt is Some(actual_entry) {
            check_instance_entry_ascription_members(
              actual_entry,
              expected_entry,
              Map([]),
              Map([]),
              Ref(-1),
            )
          }
          if name_opt is Some(name) {
            self.sig.export_instance_sigs.set(name, expected)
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
            self.sig.export_instances.set(name, expected_entry)
          }
        } else {
          raise AscribedExportTypeIncompatible
        }
      (Component, Some(ComponentType(tyidx))) =>
        if tyidx >= 0 &&
          tyidx < self.type_table.length() &&
          self.type_table[tyidx] is Some(ComponentType(decls)) {
          let actual_size = self.components
            .get(e.sortidx.idx)
            .map(c => c.size)
            .unwrap_or(1)
          let expected_comp = self.component_entry_of_typeidx(
            tyidx,
            size=actual_size,
          )
          if self.components.get(e.sortidx.idx) is Some(actual_comp) {
            check_component_ascription_compatible(
              actual_comp, expected_comp, decls,
            )
          }
          ascribed_component_entry = Some(expected_comp)
        } else {
          raise AscribedExportTypeIncompatible
        }
      (Core(0x11), Some(CoreModuleType(core_tyidx))) => {
        guard self.core_types.get(core_tyidx) is Some(Some(expected_mod_sig)) else {
          raise CoreTypeIndexNotModuleType(core_tyidx)
        }
        if self.core_modules.get(e.sortidx.idx) is Some(actual_mod) {
          check_core_module_ascription_compatible(actual_mod, expected_mod_sig)
        }
        ascribed_core_module_entry = Some({
          definition: None,
          export_kinds: Some(expected_mod_sig.export_kinds),
          export_types: Some(expected_mod_sig.export_types),
          import_types: Some(expected_mod_sig.imports),
        })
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
      _ => ()
    }

    self.record_export_alias(
      e, name_opt, ascribed_resource_id, exported_value_eq_id, ascribed_component_entry,
      ascribed_core_module_entry,
    )
  }
}
