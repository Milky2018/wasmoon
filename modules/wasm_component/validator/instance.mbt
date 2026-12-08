///|
/// Component instance section (Section 5) validation on `ComponentScope`.

///|
fn ComponentScope::collect_nested_instance_resource_subst(
  self : ComponentScope,
  actual_inst : InstanceIndexEntry?,
  expected_inst : InstanceIndexEntry,
  rid_subst : Map[Int32, Int32],
) -> Unit raise ComponentValidationError {
  if expected_inst.exported_types is Some(exp_tmap) {
    let act_tmap = actual_inst.bind(e => e.exported_types)
    let act_tsigs = actual_inst.bind(e => e.type_signatures)
    for (tname, exp_info) in exp_tmap.iter() {
      guard exp_info is Resource(expected_rid) else { continue }
      let mut resolved_rid : Int32? = None
      if act_tmap.bind(m => m.get(tname)) is Some(act_info) {
        match act_info {
          Resource(actual_rid) => resolved_rid = Some(actual_rid)
          Existing(tidx) =>
            if self.type_sig(tidx, use_known=true) is Resource(actual_rid) {
              resolved_rid = Some(actual_rid)
            }
          Opaque => ()
        }
      }
      if resolved_rid is None &&
        act_tsigs.bind(m => m.get(tname)) is Some(Resource(actual_rid)) {
        resolved_rid = Some(actual_rid)
      }
      match resolved_rid {
        Some(actual_rid) => rid_subst.set(expected_rid, actual_rid)
        None =>
          raise SectionParseError(5, "expected resource, found defined type")
      }
    }
  }
  if expected_inst.nested_instances is Some(exp_nested) {
    for (sub_name, exp_sub) in exp_nested.iter() {
      let act_sub = actual_inst
        .bind(e => e.nested_instances)
        .bind(m => m.get(sub_name))
      self.collect_nested_instance_resource_subst(act_sub, exp_sub, rid_subst)
    }
  }
}

///|
fn ComponentScope::collect_instance_resource_subst(
  self : ComponentScope,
  entry : ComponentIndexEntry,
  pending_instance_args : Array[(String, Int32)],
  pending_type_args : Array[(String, Int32)],
) -> Map[Int32, Int32] raise ComponentValidationError {
  let rid_subst : Map[Int32, Int32] = Map([])
  if entry.import_instances is Some(exp_inst_map) {
    for (name, inst_idx) in pending_instance_args {
      if exp_inst_map.get(name) is Some(exp_inst) {
        self.collect_nested_instance_resource_subst(
          self.instances.get(inst_idx),
          exp_inst,
          rid_subst,
        )
      }
    }
  } else if entry.import_instance_resource_exports is Some(inst_map) {
    for (name, inst_idx) in pending_instance_args {
      guard inst_map.get(name) is Some(exports) else { continue }
      let tmap = self.instances
        .get(inst_idx)
        .bind(inst_entry => inst_entry.exported_types)
      for (tname, expected_rid) in exports.iter() {
        guard tmap is Some(map) else {
          raise SectionParseError(5, "expected resource, found defined type")
        }
        match map.get(tname) {
          Some(Resource(actual_rid)) => rid_subst.set(expected_rid, actual_rid)
          Some(Existing(tidx)) =>
            if self.type_sig(tidx, use_known=true) is Resource(actual_rid) {
              rid_subst.set(expected_rid, actual_rid)
            } else {
              raise SectionParseError(
                5, "expected resource, found defined type",
              )
            }
          _ =>
            raise SectionParseError(5, "expected resource, found defined type")
        }
      }
    }
  }
  if (entry.import_type_bounds, entry.import_type_sigs)
    is (Some(bounds), Some(sigs)) {
    for (name, idx) in pending_type_args {
      if bounds.get(name) is Some(SubResource) &&
        sigs.get(name) is Some(Resource(expected_rid)) {
        if self.type_sig(idx, use_known=true) is Resource(actual_rid) {
          rid_subst.set(expected_rid, actual_rid)
        } else {
          raise SectionParseError(5, "expected resource, found defined type")
        }
      }
    }
  }
  rid_subst
}

///|
fn ComponentScope::validate_type_instantiate_args(
  self : ComponentScope,
  entry : ComponentIndexEntry,
  pending_type_args : Array[(String, Int32)],
  rid_subst : Map[Int32, Int32],
) -> Unit raise ComponentValidationError {
  guard (entry.import_type_bounds, entry.import_type_sigs)
    is (Some(bounds), Some(sigs)) else {
    return
  }
  for (name, idx) in pending_type_args {
    if bounds.get(name) is Some(Eq(_)) && sigs.get(name) is Some(req0) {
      let req = type_sig_subst_resources(req0, rid_subst)
      let actual = self.type_sig(idx, use_known=true)
      if actual != req {
        match (req, actual) {
          (Resource(_), Resource(_)) =>
            raise SectionParseError(5, "resource types are not the same")
          (Resource(_), _) =>
            raise SectionParseError(5, "expected resource, found defined type")
          (_, Resource(_)) =>
            raise SectionParseError(5, "expected defined type, found resource")
          _ =>
            if type_sig_has_resource_mismatch(req, actual) {
              raise SectionParseError(5, "resource types are not the same")
            } else {
              raise ComponentImportTypeMismatch("type \{name}")
            }
        }
      }
    }
  }
}

///|
fn ComponentScope::func_sig_at(
  self : ComponentScope,
  idx : Int32,
) -> FuncSigShape? {
  if idx >= 0 &&
    idx < self.func_sig_shapes.length() &&
    self.func_sig_shapes[idx] is Some(sig) {
    return Some(sig)
  }
  if idx >= 0 &&
    idx < self.func_types.length() &&
    self.func_types[idx] is Some(ft) {
    Some(self.func_sig(ft, use_known=true))
  } else {
    None
  }
}

///|
fn ComponentScope::validate_func_instantiate_args(
  self : ComponentScope,
  entry : ComponentIndexEntry,
  pending_func_args : Array[(String, Int32)],
  rid_subst : Map[Int32, Int32],
) -> Unit raise ComponentValidationError {
  guard entry.import_func_sigs is Some(func_map) else { return }
  for (name, idx) in pending_func_args {
    if func_map.get(name) is Some(expected0) &&
      self.func_sig_at(idx) is Some(actual_sig) {
      let expected = funcsig_subst_resources(expected0, rid_subst)
      if actual_sig != expected {
        if funcsig_has_resource_mismatch(expected, actual_sig) {
          raise SectionParseError(5, "resource types are not the same")
        } else {
          raise ComponentImportTypeMismatch("function")
        }
      }
    }
  }
}

///|
fn ComponentScope::validate_instance_entry_instantiate_arg(
  self : ComponentScope,
  arg_name : String,
  actual_inst : InstanceIndexEntry,
  expected_inst : InstanceIndexEntry,
  rid_subst : Map[Int32, Int32],
  eq_group_mapping : Map[Int32, Int32],
  next_fallback_id : Ref[Int32],
) -> Unit raise ComponentValidationError {
  if expected_inst.type_signatures is Some(exp_tmap) &&
    actual_inst.type_signatures is Some(act_tmap) {
    for (tname, exp_tsig0) in exp_tmap.iter() {
      if act_tmap.get(tname) is Some(act_tsig) {
        let exp_tsig = type_sig_subst_resources(exp_tsig0, rid_subst)
        if exp_tsig != Other && act_tsig != Other && act_tsig != exp_tsig {
          match (exp_tsig, act_tsig) {
            (Resource(_), Resource(_)) =>
              raise SectionParseError(5, "resource types are not the same")
            (Resource(_), _) =>
              raise SectionParseError(
                5, "expected resource, found defined type",
              )
            (_, Resource(_)) =>
              raise SectionParseError(
                5, "expected defined type, found resource",
              )
            _ =>
              if type_sig_has_resource_mismatch(exp_tsig, act_tsig) {
                raise SectionParseError(5, "resource types are not the same")
              } else {
                raise ComponentImportTypeMismatch("type \{tname}")
              }
          }
        }
      }
    }
  }
  if expected_inst.function_signatures is Some(exp_fmap) &&
    actual_inst.function_signatures is Some(act_fmap) {
    for (fname, exp_fsig0) in exp_fmap.iter() {
      if act_fmap.get(fname) is Some(act_fsig) {
        let exp_fsig = funcsig_subst_resources(exp_fsig0, rid_subst)
        if act_fsig != exp_fsig {
          if funcsig_has_resource_mismatch(exp_fsig, act_fsig) {
            raise SectionParseError(5, "resource types are not the same")
          } else {
            raise ComponentImportTypeMismatch("function")
          }
        }
      }
    }
  }
  if expected_inst.value_signatures is Some(exp_vmap) &&
    actual_inst.value_signatures is Some(act_vmap) {
    for (vname, exp_vsig0) in exp_vmap.iter() {
      if act_vmap.get(vname) is Some(act_vsig) {
        let exp_vsig = type_sig_subst_resources(exp_vsig0, rid_subst)
        if exp_vsig != Other && act_vsig != Other && act_vsig != exp_vsig {
          if type_sig_has_resource_mismatch(exp_vsig, act_vsig) {
            raise SectionParseError(5, "resource types are not the same")
          } else {
            raise ComponentImportTypeMismatch("value \{vname}")
          }
        }
      }
    }
  }
  if expected_inst.value_eq_ids is Some(exp_eq_map) {
    for (vname, exp_eq_id) in exp_eq_map.iter() {
      let act_eq_id = match actual_inst.value_eq_ids.bind(m => m.get(vname)) {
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
            raise ComponentImportTypeMismatch("value \{vname}")
          }
      }
    }
  }
  if expected_inst.exported_components is Some(exp_comps) &&
    actual_inst.exported_components is Some(act_comps) {
    for (cname, exp_comp) in exp_comps.iter() {
      if act_comps.get(cname) is Some(act_comp) {
        check_component_subtype(act_comp, exp_comp, () => {
          ComponentImportTypeMismatch("export \{cname}")
        })
      }
    }
  }
  if expected_inst.exported_core_modules is Some(exp_mods) &&
    actual_inst.exported_core_modules is Some(act_mods) {
    for (mname, exp_mod) in exp_mods.iter() {
      if act_mods.get(mname) is Some(act_mod) {
        check_core_module_entry_subtype(act_mod, exp_mod, () => {
          ComponentImportTypeMismatch("export \{mname}")
        })
      }
    }
  }
  if expected_inst.nested_instances is Some(exp_nested) &&
    actual_inst.nested_instances is Some(act_nested) {
    for (sub_name, exp_sub) in exp_nested.iter() {
      if act_nested.get(sub_name) is Some(act_sub) {
        self.validate_instance_entry_instantiate_arg(
          arg_name, act_sub, exp_sub, rid_subst, eq_group_mapping, next_fallback_id,
        )
      }
    }
  }
}

///|
fn ComponentScope::validate_instance_instantiate_args(
  self : ComponentScope,
  entry : ComponentIndexEntry,
  pending_instance_args : Array[(String, Int32)],
  rid_subst : Map[Int32, Int32],
  eq_group_mapping : Map[Int32, Int32],
  next_fallback_id : Ref[Int32],
) -> Unit raise ComponentValidationError {
  guard entry.import_instances is Some(exp_inst_map) else { return }
  for (name, inst_idx) in pending_instance_args {
    if exp_inst_map.get(name) is Some(exp_inst) &&
      self.instances.get(inst_idx) is Some(act_inst) {
      self.validate_instance_entry_instantiate_arg(
        name, act_inst, exp_inst, rid_subst, eq_group_mapping, next_fallback_id,
      )
    }
  }
}

///|
fn ComponentScope::validate_value_instantiate_args(
  self : ComponentScope,
  entry : ComponentIndexEntry,
  pending_value_args : Array[(String, Int32)],
  rid_subst : Map[Int32, Int32],
  eq_group_mapping : Map[Int32, Int32],
  next_fallback_id : Ref[Int32],
) -> Unit raise ComponentValidationError {
  if entry.import_value_sigs is Some(val_map) {
    for (name, idx) in pending_value_args {
      if val_map.get(name) is Some(expected0) &&
        self.value_types.get(idx).bind(v => v) is Some(actual) {
        let expected = type_sig_subst_resources(expected0, rid_subst)
        if expected != Other && actual != Other && actual != expected {
          if type_sig_has_resource_mismatch(expected, actual) {
            raise SectionParseError(5, "resource types are not the same")
          } else {
            raise ComponentImportTypeMismatch("value \{name}")
          }
        }
      }
    }
  }
  if entry.import_value_eq_groups is Some(eq_map) {
    for (name, idx) in pending_value_args {
      if eq_map.get(name) is Some(exp_eq_id) {
        let act_eq_id = match self.value_eq_groups.get(idx) {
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
              raise ComponentImportTypeMismatch("value \{name}")
            }
        }
      }
    }
  }
}

///|
fn ComponentScope::map_child_value_eq_id(
  self : ComponentScope,
  child_eq_id : Int32,
  eq_group_mapping : Map[Int32, Int32],
) -> Int32 {
  match eq_group_mapping.get(child_eq_id) {
    Some(parent_id) => parent_id
    None => {
      let fresh = self.alloc_value_eq_id()
      eq_group_mapping.set(child_eq_id, fresh)
      fresh
    }
  }
}

///|
fn ComponentScope::subst_instance_index_entry_resources(
  self : ComponentScope,
  inst : InstanceIndexEntry,
  rid_subst : Map[Int32, Int32],
  eq_group_mapping : Map[Int32, Int32],
) -> InstanceIndexEntry {
  let mut exported_types : Map[String, ExportedTypeInfo]? = None
  let mut type_signatures : Map[String, TypeSig]? = None
  if inst.type_signatures is Some(sig_map) {
    let out : Map[String, ExportedTypeInfo] = Map([])
    let sig_out : Map[String, TypeSig] = Map([])
    for (_, sig) in sig_map.iter() {
      if sig is Resource(rid) && rid_subst.get(rid) is None {
        rid_subst.set(rid, self.alloc_resource_id())
      }
    }
    for (name, sig0) in sig_map.iter() {
      let substituted = type_sig_subst_resources(sig0, rid_subst)
      sig_out.set(name, substituted)
      match sig0 {
        Resource(rid0) => {
          let actual_rid = rid_subst.get(rid0).unwrap_or(rid0)
          match self.find_type_idx_by_sig(Resource(actual_rid)) {
            Some(idx) => out.set(name, Existing(idx))
            None => out.set(name, Resource(actual_rid))
          }
        }
        _ =>
          match self.find_type_idx_by_sig(substituted) {
            Some(idx) => out.set(name, Existing(idx))
            None => out.set(name, Opaque)
          }
      }
    }
    exported_types = Some(out)
    type_signatures = Some(sig_out)
  }
  let function_signatures = inst.function_signatures.map(sig_map => {
    let out : Map[String, FuncSigShape] = Map([])
    for (name, sig0) in sig_map.iter() {
      out.set(name, funcsig_subst_resources(sig0, rid_subst))
    }
    out
  })
  let value_signatures = inst.value_signatures.map(sig_map => {
    let out : Map[String, TypeSig] = Map([])
    for (name, sig0) in sig_map.iter() {
      out.set(name, type_sig_subst_resources(sig0, rid_subst))
    }
    out
  })
  let value_eq_ids = inst.value_eq_ids.map(eq_map => {
    let out : Map[String, Int32] = Map([])
    for (name, cid) in eq_map.iter() {
      out.set(name, self.map_child_value_eq_id(cid, eq_group_mapping))
    }
    out
  })
  let nested_type_signatures = inst.nested_type_signatures.map(inst_map0 => {
    let out : Map[String, Map[String, TypeSig]] = Map([])
    for (inst_name, types0) in inst_map0.iter() {
      let types : Map[String, TypeSig] = Map([])
      for (name, sig0) in types0.iter() {
        types.set(name, type_sig_subst_resources(sig0, rid_subst))
      }
      out.set(inst_name, types)
    }
    out
  })
  let nested_function_signatures = inst.nested_function_signatures.map(inst_map0 => {
    let out : Map[String, Map[String, FuncSigShape]] = Map([])
    for (inst_name, funcs0) in inst_map0.iter() {
      let funcs : Map[String, FuncSigShape] = Map([])
      for (name, sig0) in funcs0.iter() {
        funcs.set(name, funcsig_subst_resources(sig0, rid_subst))
      }
      out.set(inst_name, funcs)
    }
    out
  })
  let nested_instances = inst.nested_instances.map(sub_map => {
    let out : Map[String, InstanceIndexEntry] = Map([])
    for (sub_name, sub_entry) in sub_map.iter() {
      out.set(
        sub_name,
        self.subst_instance_index_entry_resources(
          sub_entry, rid_subst, eq_group_mapping,
        ),
      )
    }
    out
  })
  {
    ..inst,
    type_indices: None,
    function_indices: None,
    exported_types,
    type_signatures,
    function_signatures,
    value_signatures,
    value_eq_ids,
    nested_type_signatures,
    nested_function_signatures,
    nested_instances,
  }
}

///|
fn ComponentScope::find_type_idx_by_sig(
  self : ComponentScope,
  target : TypeSig,
) -> Int32? {
  for i in 0..<self.type_table.length() {
    if self.type_sig(i, use_known=true) == target {
      return Some(i)
    }
  }
  None
}

///|
fn ComponentScope::validate_component_instantiate(
  self : ComponentScope,
  component_idx : Int32,
  args : Array[@component.InstantiateArg],
) -> InstanceIndexEntry raise ComponentValidationError {
  if component_idx < 0 || component_idx >= self.counts.component {
    raise InvalidComponentIndex(component_idx)
  }
  let entry = self.components
    .get(component_idx)
    .unwrap_or_else(() => ComponentIndexEntry::unknown(1))
  let pending_type_args : Array[(String, Int32)] = []
  let pending_func_args : Array[(String, Int32)] = []
  let pending_value_args : Array[(String, Int32)] = []
  let pending_instance_args : Array[(String, Int32)] = []
  let pending_component_args : Array[(String, Int32)] = []
  let seen_args : Map[String, Int32] = Map([])

  for a in args {
    self.check_sortidx(a.sortidx)
    if a.sortidx.sort is Value {
      self.consume_value(a.sortidx.idx, 5)
    }
    if seen_args.get(a.name) is Some(_) {
      raise DuplicateInstantiationArg(a.name)
    }
    seen_args.set(a.name, 1)
    if entry.import_sorts is Some(map) && map.get(a.name) is Some(sort) {
      if sort != a.sortidx.sort {
        raise ComponentImportTypeMismatch(a.name)
      }
      if sort is Func {
        pending_func_args.push((a.name, a.sortidx.idx))
      }
      if sort is Value {
        pending_value_args.push((a.name, a.sortidx.idx))
      }
      if sort is Instance {
        pending_instance_args.push((a.name, a.sortidx.idx))
        if entry.import_instance_sigs is Some(sig_map) &&
          sig_map.get(a.name) is Some(req) {
          let actual = self.instances
            .get(a.sortidx.idx)
            .bind(inst => inst.signature)
          check_instance_subtype(actual, req)
        }
      }
      if sort is Component {
        pending_component_args.push((a.name, a.sortidx.idx))
      }
      if sort is Core(0x11) &&
        entry.import_core_modules is Some(requirements) &&
        requirements.get(a.name) is Some(required) &&
        self.core_modules.get(a.sortidx.idx) is Some(actual) {
        check_core_module_subtype(actual.export_kinds, required.exports)
        if actual.export_types is Some(act_export_types) {
          for (ename, req_ty) in required.export_types.iter() {
            if act_export_types.get(ename) is Some(act_ty) &&
              !core_import_compatible(req_ty, act_ty) {
              raise ComponentImportTypeMismatch("export \{ename}")
            }
          }
        }
        check_core_module_import_subtype(
          actual.import_signature(),
          required.imports,
        )
      }
      if sort is Type {
        pending_type_args.push((a.name, a.sortidx.idx))
      }
    }
  }

  if entry.import_sorts is Some(map) {
    for (name, _) in map.iter() {
      if seen_args.get(name) is None {
        raise MissingComponentImport(name)
      }
    }
  }

  let rid_subst = self.collect_instance_resource_subst(
    entry, pending_instance_args, pending_type_args,
  )
  let eq_group_mapping : Map[Int32, Int32] = Map([])
  let next_fallback_id : Ref[Int32] = Ref(-1)
  self.validate_type_instantiate_args(entry, pending_type_args, rid_subst)
  self.validate_func_instantiate_args(entry, pending_func_args, rid_subst)
  self.validate_instance_instantiate_args(
    entry, pending_instance_args, rid_subst, eq_group_mapping, next_fallback_id,
  )
  self.validate_value_instantiate_args(
    entry, pending_value_args, rid_subst, eq_group_mapping, next_fallback_id,
  )
  if entry.import_components is Some(exp_comp_map) {
    for (name, comp_idx) in pending_component_args {
      if exp_comp_map.get(name) is Some(exp_comp) &&
        self.components.get(comp_idx) is Some(act_comp) {
        check_component_subtype(act_comp, exp_comp, () => {
          ComponentImportTypeMismatch(name)
        })
      }
    }
  }

  let inst_sig = entry.export_sorts.map(exports => {
    let nested = entry.export_instance_sigs.unwrap_or_else(() => Map([]))
    ({ exports, nested, } : InstanceSig)
  })

  let mut inst_type_map : Map[String, ExportedTypeInfo]? = None
  let mut inst_type_sig_map : Map[String, TypeSig]? = None
  if entry.export_type_sigs is Some(sig_map) {
    let out : Map[String, ExportedTypeInfo] = Map([])
    let sig_out : Map[String, TypeSig] = Map([])
    for (_, sig) in sig_map.iter() {
      if sig is Resource(rid) && rid_subst.get(rid) is None {
        rid_subst.set(rid, self.alloc_resource_id())
      }
    }
    for (name, sig0) in sig_map.iter() {
      let substituted = type_sig_subst_resources(sig0, rid_subst)
      sig_out.set(name, substituted)
      match sig0 {
        Resource(rid0) => {
          let actual_rid = rid_subst.get(rid0).unwrap_or(rid0)
          match self.find_type_idx_by_sig(Resource(actual_rid)) {
            Some(idx) => out.set(name, Existing(idx))
            None => out.set(name, Resource(actual_rid))
          }
        }
        _ =>
          match self.find_type_idx_by_sig(substituted) {
            Some(idx) => out.set(name, Existing(idx))
            None => out.set(name, Opaque)
          }
      }
    }
    inst_type_map = Some(out)
    inst_type_sig_map = Some(sig_out)
  }

  let inst_func_sig_map = entry.export_func_sigs.map(sig_map => {
    let out : Map[String, FuncSigShape] = Map([])
    for (name, sig0) in sig_map.iter() {
      out.set(name, funcsig_subst_resources(sig0, rid_subst))
    }
    out
  })

  let inst_nested_type_sigs = entry.export_instance_type_sigs.map(inst_map0 => {
    let out : Map[String, Map[String, TypeSig]] = Map([])
    for (inst_name, types0) in inst_map0.iter() {
      let types : Map[String, TypeSig] = Map([])
      for (name, sig0) in types0.iter() {
        types.set(name, type_sig_subst_resources(sig0, rid_subst))
      }
      out.set(inst_name, types)
    }
    out
  })

  let inst_nested_func_sigs = entry.export_instance_func_sigs.map(inst_map0 => {
    let out : Map[String, Map[String, FuncSigShape]] = Map([])
    for (inst_name, funcs0) in inst_map0.iter() {
      let funcs : Map[String, FuncSigShape] = Map([])
      for (name, sig0) in funcs0.iter() {
        funcs.set(name, funcsig_subst_resources(sig0, rid_subst))
      }
      out.set(inst_name, funcs)
    }
    out
  })

  let inst_value_sig_map = entry.export_value_sigs.map(sig_map => {
    let out : Map[String, TypeSig] = Map([])
    for (name, sig0) in sig_map.iter() {
      out.set(name, type_sig_subst_resources(sig0, rid_subst))
    }
    out
  })

  let inst_value_eq_map = entry.export_value_eq_groups.map(eq_map => {
    let out : Map[String, Int32] = Map([])
    for (name, cid) in eq_map.iter() {
      out.set(name, self.map_child_value_eq_id(cid, eq_group_mapping))
    }
    out
  })

  let inst_nested_instances : Map[String, InstanceIndexEntry]? = match
    entry.export_instances {
    Some(inst_map0) if !inst_map0.is_empty() => {
      let out : Map[String, InstanceIndexEntry] = Map([])
      for (inst_name, sub_inst) in inst_map0.iter() {
        out.set(
          inst_name,
          self.subst_instance_index_entry_resources(
            sub_inst, rid_subst, eq_group_mapping,
          ),
        )
      }
      Some(out)
    }
    _ => None
  }

  {
    signature: inst_sig,
    size: entry.size,
    type_indices: None,
    function_indices: None,
    exported_types: inst_type_map,
    type_signatures: inst_type_sig_map,
    function_signatures: inst_func_sig_map,
    value_signatures: inst_value_sig_map,
    value_eq_ids: inst_value_eq_map,
    exported_components: entry.export_components,
    exported_core_modules: entry.export_core_modules,
    nested_type_signatures: inst_nested_type_sigs,
    nested_function_signatures: inst_nested_func_sigs,
    nested_instances: inst_nested_instances,
    in_interface: false,
  }
}

///|
fn ComponentScope::validate_inline_instance_exports(
  self : ComponentScope,
  inline_exports : Array[@component.InlineExport],
) -> InstanceIndexEntry raise ComponentValidationError {
  let map : Map[String, @component.Sort] = Map([])
  let nested : Map[String, InstanceSig] = Map([])
  let mut size = 1
  let t_idxs : Array[Int32] = []
  let f_idxs : Array[Int32] = []
  let type_map : Map[String, ExportedTypeInfo] = Map([])
  let type_sig_map : Map[String, TypeSig] = Map([])
  let func_map : Map[String, FuncSigShape] = Map([])
  let val_map : Map[String, TypeSig] = Map([])
  let val_eq_map : Map[String, Int32] = Map([])
  let comp_map : Map[String, ComponentIndexEntry] = Map([])
  let core_mod_map : Map[String, CoreModuleIndexEntry] = Map([])
  let nested_types : Map[String, Map[String, TypeSig]] = Map([])
  let nested_funcs : Map[String, Map[String, FuncSigShape]] = Map([])
  let nested_insts : Map[String, InstanceIndexEntry] = Map([])
  let mut any_vals = false
  let mut any_val_eqs = false
  let mut any_comps = false
  let mut any_core_mods = false
  let mut any_nested_types = false
  let mut any_nested_funcs = false
  let mut any_nested_insts = false

  for ex in inline_exports {
    self.check_sortidx(ex.sortidx)
    if ex.sortidx.sort is Value {
      self.consume_value(ex.sortidx.idx, 5)
    }
    validate_name_attributes_string(
      5,
      ex.name,
      ex.attributes,
      ex.sortidx.sort,
      self.cfg,
    )
    if self.cfg.wit_names && parse_bracket_resource_name(ex.name) is Some(_) {
      raise SectionParseError(
        5, "resource used in function does not have a name in this context",
      )
    }
    validate_extern_name_string(ex.name, self.cfg)
    if map.get(ex.name) is Some(_) {
      raise DuplicateExportName(ex.name)
    }
    map.set(ex.name, ex.sortidx.sort)
    match ex.sortidx.sort {
      Type => {
        t_idxs.push(ex.sortidx.idx)
        type_map.set(ex.name, Existing(ex.sortidx.idx))
        type_sig_map.set(ex.name, self.type_sig(ex.sortidx.idx, use_known=true))
      }
      Func => {
        f_idxs.push(ex.sortidx.idx)
        if self.func_sig_at(ex.sortidx.idx) is Some(s) {
          func_map.set(ex.name, s)
        }
      }
      Value => {
        if self.value_types.get(ex.sortidx.idx).bind(v => v) is Some(vs) {
          val_map.set(ex.name, vs)
          any_vals = true
        }
        if self.value_eq_groups.get(ex.sortidx.idx) is Some(eq_id) {
          val_eq_map.set(ex.name, eq_id)
          any_val_eqs = true
        }
      }
      Component =>
        if self.components.get(ex.sortidx.idx) is Some(comp) {
          comp_map.set(ex.name, comp)
          any_comps = true
        }
      Core(0x11) =>
        if self.core_modules.get(ex.sortidx.idx) is Some(m) {
          core_mod_map.set(ex.name, m)
          any_core_mods = true
        }
      Instance =>
        if self.instances.get(ex.sortidx.idx) is Some(sub) {
          if sub.signature is Some(sig) {
            nested.set(ex.name, sig)
          }
          if sub.type_signatures is Some(ts) {
            nested_types.set(ex.name, ts)
            any_nested_types = true
          }
          if sub.function_signatures is Some(fs) {
            nested_funcs.set(ex.name, fs)
            any_nested_funcs = true
          }
          nested_insts.set(ex.name, sub)
          any_nested_insts = true
        }
      _ => ()
    }
    let delta = match ex.sortidx.sort {
      Instance =>
        self.instances.get(ex.sortidx.idx).map(entry => entry.size).unwrap_or(1)
      Component =>
        self.components
        .get(ex.sortidx.idx)
        .map(entry => entry.size)
        .unwrap_or(1)
      _ => 1
    }
    size = add_type_size(size, delta)
  }

  {
    signature: Some({ exports: map, nested, }),
    size,
    type_indices: Some(t_idxs),
    function_indices: Some(f_idxs),
    exported_types: Some(type_map),
    type_signatures: Some(type_sig_map),
    function_signatures: Some(func_map),
    value_signatures: if any_vals {
      Some(val_map)
    } else {
      None
    },
    value_eq_ids: if any_val_eqs {
      Some(val_eq_map)
    } else {
      None
    },
    exported_components: if any_comps {
      Some(comp_map)
    } else {
      None
    },
    exported_core_modules: if any_core_mods {
      Some(core_mod_map)
    } else {
      None
    },
    nested_type_signatures: if any_nested_types {
      Some(nested_types)
    } else {
      None
    },
    nested_function_signatures: if any_nested_funcs {
      Some(nested_funcs)
    } else {
      None
    },
    nested_instances: if any_nested_insts {
      Some(nested_insts)
    } else {
      None
    },
    in_interface: false,
  }
}

///|
fn ComponentScope::validate_instances(
  self : ComponentScope,
  declarations : Array[@component.Instance],
) -> Unit raise ComponentValidationError {
  for inst in declarations {
    let entry = match inst.expr {
      Instantiate(component_idx, args) =>
        self.validate_component_instantiate(component_idx, args)
      InlineExports(inline_exports) =>
        self.validate_inline_instance_exports(inline_exports)
    }
    self.instances.push(entry)
    self.counts.instance += 1
  }
}
