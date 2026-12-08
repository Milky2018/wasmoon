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
fn collect_instance_subresource_subst(
  sub_inst : InstanceIndexEntry?,
  super_inst : InstanceIndexEntry,
  sub_pre_subst : Map[Int32, Int32],
  super_to_sub_rid : Map[Int32, Int32],
  on_mismatch : () -> ComponentValidationError,
) -> Unit raise ComponentValidationError {
  if super_inst.exported_types is Some(super_tmap) {
    let sub_tsigs = sub_inst.bind(e => e.type_signatures)
    for (tname, super_info) in super_tmap.iter() {
      guard super_info is Resource(super_rid) else { continue }
      match sub_tsigs.bind(m => m.get(tname)) {
        Some(sub_sig0) =>
          match type_sig_subst_resources(sub_sig0, sub_pre_subst) {
            Resource(sub_rid) => super_to_sub_rid.set(super_rid, sub_rid)
            _ => raise on_mismatch()
          }
        None =>
          if sub_inst.bind(e => e.exported_types) is Some(_) {
            raise on_mismatch()
          }
      }
    }
  }
  if super_inst.nested_instances is Some(super_nested) {
    for (sub_name, super_child) in super_nested.iter() {
      let sub_child = sub_inst
        .bind(e => e.nested_instances)
        .bind(m => m.get(sub_name))
      collect_instance_subresource_subst(
        sub_child, super_child, sub_pre_subst, super_to_sub_rid, on_mismatch,
      )
    }
  }
}

///|
fn seed_instance_value_eq_ids(
  inst : InstanceIndexEntry,
  exp_to_effective_eq : Map[Int32, Int32],
) -> Unit {
  if inst.value_eq_ids is Some(eq_map) {
    for (_, eq_id) in eq_map.iter() {
      exp_to_effective_eq.set(eq_id, eq_id)
    }
  }
  if inst.nested_instances is Some(nested) {
    for (_, child) in nested.iter() {
      seed_instance_value_eq_ids(child, exp_to_effective_eq)
    }
  }
}

///|
fn max_instance_value_eq_id(
  inst : InstanceIndexEntry,
  current_max : Int32,
) -> Int32 {
  let mut hi = current_max
  if inst.value_eq_ids is Some(eq_map) {
    for (_, eq_id) in eq_map.iter() {
      if eq_id > hi {
        hi = eq_id
      }
    }
  }
  if inst.nested_instances is Some(nested) {
    for (_, child) in nested.iter() {
      hi = max_instance_value_eq_id(child, hi)
    }
  }
  hi
}

///|
fn check_core_module_entry_subtype(
  actual : CoreModuleIndexEntry,
  expected : CoreModuleIndexEntry,
  on_mismatch : () -> ComponentValidationError,
) -> Unit raise ComponentValidationError {
  if expected.export_kinds is Some(exp_kinds) &&
    actual.export_kinds is Some(act_kinds) {
    for (ename, exp_kind) in exp_kinds.iter() {
      match act_kinds.get(ename) {
        Some(act_kind) => if act_kind != exp_kind { raise on_mismatch() }
        None => raise on_mismatch()
      }
    }
  }
  if expected.export_types is Some(exp_types) &&
    actual.export_types is Some(act_types) {
    for (ename, exp_ty) in exp_types.iter() {
      if act_types.get(ename) is Some(act_ty) &&
        !core_import_compatible(exp_ty, act_ty) {
        raise on_mismatch()
      }
    }
  }
  if actual.import_signature() is Some(act_imports) &&
    expected.import_signature() is Some(exp_imports) {
    for (ikey, act_ty) in act_imports.iter() {
      match exp_imports.get(ikey) {
        Some(exp_ty) =>
          if !core_import_compatible(act_ty, exp_ty) {
            raise on_mismatch()
          }
        None => raise on_mismatch()
      }
    }
  }
}

///|
fn check_core_module_ascription_compatible(
  actual : CoreModuleIndexEntry,
  expected : CoreModuleTypeSignature,
) -> Unit raise ComponentValidationError {
  check_core_module_entry_subtype(
    actual,
    {
      definition: None,
      export_kinds: Some(expected.export_kinds),
      export_types: Some(expected.export_types),
      import_types: Some(expected.imports),
    },
    () => AscribedExportTypeIncompatible,
  )
}

///|
fn check_instance_sort_subtype(
  actual : InstanceSig?,
  expected : InstanceSig,
  on_mismatch : () -> ComponentValidationError,
) -> Unit raise ComponentValidationError {
  if actual is Some(sig) {
    for (name, expected_sort) in expected.exports.iter() {
      match sig.exports.get(name) {
        Some(actual_sort) =>
          if actual_sort != expected_sort {
            raise on_mismatch()
          } else if expected.nested.get(name) is Some(expected_child) &&
            sig.nested.get(name) is Some(actual_child) {
            check_instance_sort_subtype(
              Some(actual_child),
              expected_child,
              on_mismatch,
            )
          }
        None => raise on_mismatch()
      }
    }
  }
}

///|
fn check_instance_entry_subtype(
  sub_inst : InstanceIndexEntry,
  super_inst : InstanceIndexEntry,
  sub_rid_subst : Map[Int32, Int32],
  super_rid_subst : Map[Int32, Int32],
  on_value_eq : (Int32, Int32?) -> Unit raise ComponentValidationError,
  on_mismatch : () -> ComponentValidationError,
) -> Unit raise ComponentValidationError {
  if super_inst.signature is Some(super_sig) {
    check_instance_sort_subtype(sub_inst.signature, super_sig, on_mismatch)
  }
  if super_inst.type_signatures is Some(super_tmap) {
    for (tname, super_tsig0) in super_tmap.iter() {
      let super_tsig = type_sig_subst_resources(super_tsig0, super_rid_subst)
      match sub_inst.type_signatures.bind(m => m.get(tname)) {
        Some(sub_tsig0) => {
          let sub_tsig = type_sig_subst_resources(sub_tsig0, sub_rid_subst)
          if super_tsig != Other && sub_tsig != Other && sub_tsig != super_tsig {
            raise on_mismatch()
          }
        }
        None => if sub_inst.exported_types is Some(_) { raise on_mismatch() }
      }
    }
  }
  if super_inst.function_signatures is Some(super_fmap) &&
    sub_inst.function_signatures is Some(sub_fmap) {
    for (fname, super_fsig0) in super_fmap.iter() {
      let super_fsig = funcsig_subst_resources(super_fsig0, super_rid_subst)
      if sub_fmap.get(fname) is Some(sub_fsig0) {
        let sub_fsig = funcsig_subst_resources(sub_fsig0, sub_rid_subst)
        if sub_fsig != super_fsig {
          raise on_mismatch()
        }
      }
    }
  }
  if super_inst.value_signatures is Some(super_vmap) &&
    sub_inst.value_signatures is Some(sub_vmap) {
    for (vname, super_vsig0) in super_vmap.iter() {
      let super_vsig = type_sig_subst_resources(super_vsig0, super_rid_subst)
      if sub_vmap.get(vname) is Some(sub_vsig0) {
        let sub_vsig = type_sig_subst_resources(sub_vsig0, sub_rid_subst)
        if super_vsig != Other && sub_vsig != Other && sub_vsig != super_vsig {
          raise on_mismatch()
        }
      }
    }
  }
  if super_inst.value_eq_ids is Some(super_eq_map) {
    for (vname, super_eq_id) in super_eq_map.iter() {
      on_value_eq(super_eq_id, sub_inst.value_eq_ids.bind(m => m.get(vname)))
    }
  }
  if super_inst.exported_components is Some(super_comps) &&
    sub_inst.exported_components is Some(sub_comps) {
    for (cname, super_comp) in super_comps.iter() {
      if sub_comps.get(cname) is Some(sub_comp) {
        check_component_subtype(sub_comp, super_comp, on_mismatch)
      }
    }
  }
  if super_inst.exported_core_modules is Some(super_mods) &&
    sub_inst.exported_core_modules is Some(sub_mods) {
    for (mname, super_mod) in super_mods.iter() {
      if sub_mods.get(mname) is Some(sub_mod) {
        check_core_module_entry_subtype(sub_mod, super_mod, on_mismatch)
      }
    }
  }
  if super_inst.nested_instances is Some(super_nested) &&
    sub_inst.nested_instances is Some(sub_nested) {
    for (sub_name, super_child) in super_nested.iter() {
      if sub_nested.get(sub_name) is Some(sub_child) {
        check_instance_entry_subtype(
          sub_child, super_child, sub_rid_subst, super_rid_subst, on_value_eq, on_mismatch,
        )
      }
    }
  }
}

///|
fn check_component_subtype(
  actual : ComponentIndexEntry,
  expected : ComponentIndexEntry,
  on_mismatch : () -> ComponentValidationError,
) -> Unit raise ComponentValidationError {
  // Contravariant import sorts: every import required by `actual` must be
  // supplied by `expected` with matching sort.
  if actual.import_sorts is Some(act_imp_sorts) && !act_imp_sorts.is_empty() {
    guard expected.import_sorts is Some(exp_imp_sorts) else {
      raise on_mismatch()
    }
    for (iname, act_sort) in act_imp_sorts.iter() {
      match exp_imp_sorts.get(iname) {
        Some(exp_sort) => if exp_sort != act_sort { raise on_mismatch() }
        None => raise on_mismatch()
      }
    }
  }
  // Covariant export sorts: every export required by `expected` must be
  // provided by `actual` with matching sort.
  if expected.export_sorts is Some(exp_exp_sorts) && !exp_exp_sorts.is_empty() {
    guard actual.export_sorts is Some(act_exp_sorts) else {
      raise on_mismatch()
    }
    for (ename, exp_sort) in exp_exp_sorts.iter() {
      match act_exp_sorts.get(ename) {
        Some(act_sort) => if act_sort != exp_sort { raise on_mismatch() }
        None => raise on_mismatch()
      }
    }
  }

  // Step 1: Collect `act_to_exp_rid` from all `SubResource`s imported by
  // `actual` (both top-level and inside imported instances).
  let act_to_exp_rid : Map[Int32, Int32] = Map([])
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
                act_to_exp_rid.set(act_rid, exp_rid)
              }
            Some(_) => raise on_mismatch()
            None => ()
          }
        Eq(_) =>
          if exp_bounds.get(iname) is Some(SubResource) {
            raise on_mismatch()
          }
      }
    }
  }
  if actual.import_instances is Some(act_insts) &&
    expected.import_instances is Some(exp_insts) {
    for (iname, act_inst) in act_insts.iter() {
      if exp_insts.get(iname) is Some(exp_inst) {
        collect_instance_subresource_subst(
          Some(exp_inst),
          act_inst,
          Map([]),
          act_to_exp_rid,
          on_mismatch,
        )
      }
    }
  }

  // Step 2: Seed `exp_to_effective_eq` with all value identities declared on
  // `expected`'s imports so that export `(eq $import)` constraints check
  // input-to-output value correspondences accurately.
  let act_to_exp_val_eq : Map[Int32, Int32] = Map([])
  let exp_to_effective_eq : Map[Int32, Int32] = Map([])
  let imp_fallback : Ref[Int32] = Ref(-1)
  if expected.import_value_eq_groups is Some(exp_imp_eqs) {
    for (_, exp_id) in exp_imp_eqs.iter() {
      exp_to_effective_eq.set(exp_id, exp_id)
    }
  }
  if expected.import_instances is Some(exp_insts) {
    for (_, exp_inst) in exp_insts.iter() {
      seed_instance_value_eq_ids(exp_inst, exp_to_effective_eq)
    }
  }
  fn bind_import_value_eq(
    act_eq_id : Int32,
    exp_eq_opt : Int32?,
  ) -> Unit raise ComponentValidationError {
    let exp_eq_id = match exp_eq_opt {
      Some(id) => id
      None => {
        let id = imp_fallback.val
        imp_fallback.val -= 1
        id
      }
    }
    exp_to_effective_eq.set(exp_eq_id, exp_eq_id)
    match act_to_exp_val_eq.get(act_eq_id) {
      None => act_to_exp_val_eq.set(act_eq_id, exp_eq_id)
      Some(prev) => if prev != exp_eq_id { raise on_mismatch() }
    }
  }

  // Step 3: Validate contravariant imports using `act_to_exp_rid`.
  if actual.import_type_bounds is Some(act_bounds) &&
    actual.import_type_sigs is Some(act_tsigs) &&
    expected.import_type_sigs is Some(exp_tsigs) {
    for (iname, act_bound) in act_bounds.iter() {
      if act_bound is Eq(_) &&
        act_tsigs.get(iname) is Some(act_sig0) &&
        exp_tsigs.get(iname) is Some(exp_sig) {
        let act_sig = type_sig_subst_resources(act_sig0, act_to_exp_rid)
        if act_sig != Other && exp_sig != Other && act_sig != exp_sig {
          raise on_mismatch()
        }
      }
    }
  }
  if actual.import_func_sigs is Some(act_fsigs) &&
    expected.import_func_sigs is Some(exp_fsigs) {
    for (iname, act_fsig0) in act_fsigs.iter() {
      if exp_fsigs.get(iname) is Some(exp_fsig) {
        let act_fsig = funcsig_subst_resources(act_fsig0, act_to_exp_rid)
        if act_fsig != exp_fsig {
          raise on_mismatch()
        }
      }
    }
  }
  if actual.import_value_sigs is Some(act_vsigs) &&
    expected.import_value_sigs is Some(exp_vsigs) {
    for (iname, act_vsig0) in act_vsigs.iter() {
      if exp_vsigs.get(iname) is Some(exp_vsig) {
        let act_vsig = type_sig_subst_resources(act_vsig0, act_to_exp_rid)
        if act_vsig != Other && exp_vsig != Other && act_vsig != exp_vsig {
          raise on_mismatch()
        }
      }
    }
  }
  if actual.import_value_eq_groups is Some(act_eq_map) {
    for (iname, act_eq_id) in act_eq_map.iter() {
      bind_import_value_eq(
        act_eq_id,
        expected.import_value_eq_groups.bind(m => m.get(iname)),
      )
    }
  }
  if actual.import_instances is Some(act_insts) &&
    expected.import_instances is Some(exp_insts) {
    for (iname, act_inst) in act_insts.iter() {
      if exp_insts.get(iname) is Some(exp_inst) {
        check_instance_entry_subtype(
          exp_inst,
          act_inst,
          Map([]),
          act_to_exp_rid,
          bind_import_value_eq,
          on_mismatch,
        )
      }
    }
  }
  if actual.import_components is Some(act_comps) &&
    expected.import_components is Some(exp_comps) {
    for (iname, act_sub_comp) in act_comps.iter() {
      if exp_comps.get(iname) is Some(exp_sub_comp) {
        check_component_subtype(exp_sub_comp, act_sub_comp, on_mismatch)
      }
    }
  }
  if actual.import_core_modules is Some(act_mods) &&
    expected.import_core_modules is Some(exp_mods) {
    for (iname, act_req) in act_mods.iter() {
      if exp_mods.get(iname) is Some(exp_req) {
        for (ename, act_kind) in act_req.exports.iter() {
          if exp_req.exports.get(ename) != Some(act_kind) {
            raise on_mismatch()
          }
        }
        for (ename, act_ty) in act_req.export_types.iter() {
          if exp_req.export_types.get(ename) is Some(exp_ty) &&
            !core_import_compatible(act_ty, exp_ty) {
            raise on_mismatch()
          }
        }
        for (ikey, exp_ty) in exp_req.imports.iter() {
          match act_req.imports.get(ikey) {
            Some(act_ty) =>
              if !core_import_compatible(exp_ty, act_ty) {
                raise on_mismatch()
              }
            None => raise on_mismatch()
          }
        }
      }
    }
  }

  // Step 4: Collect `exp_export_to_act_rid` from existential `SubResource`
  // exports declared on `expected` (top-level and inside exported instances),
  // after translating `actual`'s imported resource IDs via `act_to_exp_rid`.
  let exp_export_to_act_rid : Map[Int32, Int32] = Map([])
  if expected.export_subresources is Some(exp_subres) &&
    expected.export_type_sigs is Some(exp_tsigs) {
    for (ename, is_sub) in exp_subres.iter() {
      if is_sub && exp_tsigs.get(ename) is Some(Resource(exp_rid)) {
        match actual.export_type_sigs.bind(m => m.get(ename)) {
          Some(act_sig0) =>
            match type_sig_subst_resources(act_sig0, act_to_exp_rid) {
              Resource(act_rid1) => exp_export_to_act_rid.set(exp_rid, act_rid1)
              _ => raise on_mismatch()
            }
          None => ()
        }
      }
    }
  }
  if expected.export_instances is Some(exp_insts) {
    for (ename, exp_inst) in exp_insts.iter() {
      let act_inst = actual.export_instances.bind(m => m.get(ename))
      collect_instance_subresource_subst(
        act_inst, exp_inst, act_to_exp_rid, exp_export_to_act_rid, on_mismatch,
      )
    }
  }

  // Step 5: Validate covariant exports.
  if expected.export_type_sigs is Some(exp_tsigs) &&
    actual.export_type_sigs is Some(act_tsigs) {
    for (ename, exp_sig0) in exp_tsigs.iter() {
      let exp_sig = type_sig_subst_resources(exp_sig0, exp_export_to_act_rid)
      if act_tsigs.get(ename) is Some(act_sig0) {
        let act_sig = type_sig_subst_resources(act_sig0, act_to_exp_rid)
        if exp_sig != Other && act_sig != Other && act_sig != exp_sig {
          raise on_mismatch()
        }
      }
    }
  }
  if expected.export_func_sigs is Some(exp_fsigs) &&
    actual.export_func_sigs is Some(act_fsigs) {
    for (ename, exp_fsig0) in exp_fsigs.iter() {
      let exp_fsig = funcsig_subst_resources(exp_fsig0, exp_export_to_act_rid)
      if act_fsigs.get(ename) is Some(act_fsig0) {
        let act_fsig = funcsig_subst_resources(act_fsig0, act_to_exp_rid)
        if act_fsig != exp_fsig {
          raise on_mismatch()
        }
      }
    }
  }
  if expected.export_value_sigs is Some(exp_vsigs) &&
    actual.export_value_sigs is Some(act_vsigs) {
    for (ename, exp_vsig0) in exp_vsigs.iter() {
      let exp_vsig = type_sig_subst_resources(exp_vsig0, exp_export_to_act_rid)
      if act_vsigs.get(ename) is Some(act_vsig0) {
        let act_vsig = type_sig_subst_resources(act_vsig0, act_to_exp_rid)
        if exp_vsig != Other && act_vsig != Other && act_vsig != exp_vsig {
          raise on_mismatch()
        }
      }
    }
  }
  let mut hi_eq_id = 0
  for (k, v) in exp_to_effective_eq.iter() {
    if k > hi_eq_id {
      hi_eq_id = k
    }
    if v > hi_eq_id {
      hi_eq_id = v
    }
  }
  if expected.export_value_eq_groups is Some(exp_eq_map) {
    for (_, eq_id) in exp_eq_map.iter() {
      if eq_id > hi_eq_id {
        hi_eq_id = eq_id
      }
    }
  }
  if expected.export_instances is Some(exp_insts) {
    for (_, exp_inst) in exp_insts.iter() {
      hi_eq_id = max_instance_value_eq_id(exp_inst, hi_eq_id)
    }
  }
  let next_adapter_eq_id : Ref[Int32] = Ref(hi_eq_id + 1)
  fn check_export_value_eq(
    exp_export_eq_id : Int32,
    act_export_eq_opt : Int32?,
  ) -> Unit raise ComponentValidationError {
    let effective_act_id = match act_export_eq_opt {
      Some(act_id) =>
        match act_to_exp_val_eq.get(act_id) {
          Some(mapped) => mapped
          None => {
            let fresh = next_adapter_eq_id.val
            next_adapter_eq_id.val += 1
            act_to_exp_val_eq.set(act_id, fresh)
            fresh
          }
        }
      None => {
        let fresh = next_adapter_eq_id.val
        next_adapter_eq_id.val += 1
        fresh
      }
    }
    match exp_to_effective_eq.get(exp_export_eq_id) {
      None => exp_to_effective_eq.set(exp_export_eq_id, effective_act_id)
      Some(bound_id) => if bound_id != effective_act_id { raise on_mismatch() }
    }
  }
  if expected.export_value_eq_groups is Some(exp_eq_map) {
    for (ename, exp_eq_id) in exp_eq_map.iter() {
      check_export_value_eq(
        exp_eq_id,
        actual.export_value_eq_groups.bind(m => m.get(ename)),
      )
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
        check_instance_sort_subtype(act_inst_sig, exp_inst_sig, on_mismatch)
      }
      if actual.export_instances.bind(m => m.get(ename)) is Some(act_inst) {
        check_instance_entry_subtype(
          act_inst, exp_inst, act_to_exp_rid, exp_export_to_act_rid, check_export_value_eq,
          on_mismatch,
        )
      }
    }
  }
  if expected.export_components is Some(exp_comps) &&
    actual.export_components is Some(act_comps) {
    for (ename, exp_sub_comp) in exp_comps.iter() {
      if act_comps.get(ename) is Some(act_sub_comp) {
        check_component_subtype(act_sub_comp, exp_sub_comp, on_mismatch)
      }
    }
  }
  if expected.export_core_modules is Some(exp_mods) &&
    actual.export_core_modules is Some(act_mods) {
    for (ename, exp_mod) in exp_mods.iter() {
      if act_mods.get(ename) is Some(act_mod) {
        check_core_module_entry_subtype(act_mod, exp_mod, on_mismatch)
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
      if ascribed_resource_id is Some(_) ||
        (
          e.sortidx.idx >= 0 &&
          e.sortidx.idx < self.local_resource_types.length() &&
          self.local_resource_types[e.sortidx.idx]
        ) {
        self.sig.export_subresources.set(name, true)
      }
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
    if e.sortidx.sort is Component &&
      name_opt is Some(name) &&
      self.components.get(e.sortidx.idx) is Some(comp_entry) {
      self.sig.export_components.set(name, comp_entry)
    }
    if e.sortidx.sort is Core(0x11) &&
      name_opt is Some(name) &&
      self.core_modules.get(e.sortidx.idx) is Some(mod_entry) {
      self.sig.export_core_modules.set(name, mod_entry)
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
            exported_components: extracted.exported_components,
            exported_core_modules: extracted.exported_core_modules,
            nested_type_signatures: extracted.nested_type_sigs,
            nested_function_signatures: extracted.nested_func_sigs,
            nested_instances: extracted.nested_instances,
            in_interface: true,
          }
          if actual_entry_opt is Some(actual_entry) {
            let eq_group_mapping : Map[Int32, Int32] = Map([])
            let next_fallback_id : Ref[Int32] = Ref(-1)
            check_instance_entry_subtype(
              actual_entry,
              expected_entry,
              Map([]),
              Map([]),
              (exp_eq_id, act_eq_opt) => {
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
              () => AscribedExportTypeIncompatible,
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
          self.type_table[tyidx] is Some(ComponentType(_)) {
          let actual_size = self.components
            .get(e.sortidx.idx)
            .map(c => c.size)
            .unwrap_or(1)
          let expected_comp = self.component_entry_of_typeidx(
            tyidx,
            size=actual_size,
          )
          if self.components.get(e.sortidx.idx) is Some(actual_comp) {
            check_component_subtype(actual_comp, expected_comp, () => {
              AscribedExportTypeIncompatible
            })
          }
          ascribed_component_entry = Some(expected_comp)
          if name_opt is Some(name) {
            self.sig.export_components.set(name, expected_comp)
          }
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
        let ascribed_mod : CoreModuleIndexEntry = {
          definition: None,
          export_kinds: Some(expected_mod_sig.export_kinds),
          export_types: Some(expected_mod_sig.export_types),
          import_types: Some(expected_mod_sig.imports),
        }
        ascribed_core_module_entry = Some(ascribed_mod)
        if name_opt is Some(name) {
          self.sig.export_core_modules.set(name, ascribed_mod)
        }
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
