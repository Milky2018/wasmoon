///|
/// Component instance section (Section 5) validation on `ComponentScope`.

///|
fn ComponentScope::collect_instantiate_resource_subst(
  self : ComponentScope,
  entry : ComponentIndexEntry,
  args : Array[@component.InstantiateArg],
) -> Map[Int32, Int32] raise ComponentValidationError {
  let rid_subst : Map[Int32, Int32] = Map([])
  guard entry.known else { return rid_subst }
  for a in args {
    guard entry.imports.get(a.name) is Some(exp_ext) else { continue }
    match (a.sortidx.sort, exp_ext) {
      (Instance, Instance(exp_inst)) => {
        let act_inst = self.items.instances.get(a.sortidx.idx)
        collect_instance_subresource_subst(
          act_inst,
          exp_inst,
          Map([]),
          rid_subst,
          InstantiateArg,
        )
        record_instantiate_instance_defined_type_subst(
          act_inst, exp_inst, rid_subst,
        )
      }
      (
        Type,
        Type(
          sig=Resource(expected_rid, def_id=expected_def_id),
          is_sub_resource=true,
          ..
        ),
      ) =>
        if self.type_sig(a.sortidx.idx, use_known=true)
          is Resource(actual_rid, def_id=actual_def_id) {
          rid_subst.set(expected_rid, actual_rid)
          if expected_def_id != 0 && actual_def_id != 0 {
            rid_subst.set(res_def_subst_key(expected_def_id), actual_def_id)
          }
        } else {
          raise SectionParseError(5, "expected resource, found defined type")
        }
      (Type, Type(sig=exp_sig, is_sub_resource=false, ..)) =>
        record_instantiate_defined_type_subst(
          exp_sig,
          self.type_sig(a.sortidx.idx, use_known=true),
          rid_subst,
        )
      _ => ()
    }
  }
  rid_subst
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
fn ComponentScope::seed_fresh_instantiation_resources(
  self : ComponentScope,
  exports0 : Map[String, ExternSig],
  rid_subst : Map[Int32, Int32],
) -> Unit {
  for (_, ext) in exports0.iter() {
    match ext {
      Type(sig=Resource(rid, def_id~), is_sub_resource=true, ..) => {
        if rid_subst.get(rid) is None {
          let fresh = self.alloc_resource_id()
          self.types.owned_resource_ids.set(fresh, true)
          rid_subst.set(rid, fresh)
        }
        if def_id != 0 && def_id != rid {
          let def_key = res_def_subst_key(def_id)
          if rid_subst.get(def_key) is None {
            rid_subst.set(def_key, self.alloc_resource_id())
          }
        }
      }
      Instance(sub_inst) =>
        self.seed_fresh_instantiation_resources(sub_inst.exports, rid_subst)
      _ => ()
    }
  }
}

///|
fn ComponentScope::subst_extern_map_for_instantiation(
  self : ComponentScope,
  exports0 : Map[String, ExternSig],
  rid_subst : Map[Int32, Int32],
  eq_group_mapping : Map[Int32, Int32],
) -> Map[String, ExternSig] {
  let out : Map[String, ExternSig] = Map([])
  for (name, ext) in exports0.iter() {
    let mapped : ExternSig = match ext {
      Type(sig=sig0, slot=slot0, ..) => {
        let substituted = type_sig_subst_resources(sig0, rid_subst)
        let info : ExportedTypeInfo = match substituted {
          Resource(actual_rid, def_id=_) =>
            match self.find_type_idx_by_sig(substituted) {
              Some(idx) => Existing(idx)
              None => Resource(actual_rid)
            }
          _ =>
            match self.find_type_idx_by_sig(substituted) {
              Some(idx) => Existing(idx)
              None => Opaque
            }
        }
        let slot = slot0.map(s => slot_subst_resources(s, rid_subst))
        Type(
          sig=substituted,
          is_sub_resource=false,
          exported_info=Some(info),
          slot~,
        )
      }
      Func(sig_opt) =>
        Func(sig_opt.map(s => funcsig_subst_resources(s, rid_subst)))
      Value(sig~, eq_id~) =>
        Value(
          sig=sig.map(s => type_sig_subst_resources(s, rid_subst)),
          eq_id=eq_id.map(cid => {
            self.map_child_value_eq_id(cid, eq_group_mapping)
          }),
        )
      Instance(sub_inst) =>
        Instance({
          ..sub_inst,
          type_indices: None,
          function_indices: None,
          interface_role: Local,
          exports: self.subst_extern_map_for_instantiation(
            sub_inst.exports,
            rid_subst,
            eq_group_mapping,
          ),
        })
      Component(c) => Component(component_entry_subst_resources(c, rid_subst))
      CoreModule(m) => CoreModule(m)
      Other(s) => Other(s)
    }
    out.set(name, mapped)
  }
  out
}

///|
fn ComponentScope::validate_instantiate_typed_args(
  self : ComponentScope,
  entry : ComponentIndexEntry,
  args : Array[@component.InstantiateArg],
  rid_subst : Map[Int32, Int32],
  eq_group_mapping : Map[Int32, Int32],
) -> Unit raise ComponentValidationError {
  guard entry.known else { return }
  let next_fallback_id : Ref[Int32] = Ref(-1)
  fn bind_val_eq(
    vname : String,
    exp_eq_id : Int32,
    act_eq_opt : Int32?,
  ) -> Unit raise ComponentValidationError {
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
          raise ComponentImportTypeMismatch("value \{vname}")
        }
    }
  }

  for a in args {
    guard entry.imports.get(a.name) is Some(exp_ext) else { continue }
    let idx = a.sortidx.idx
    match (a.sortidx.sort, exp_ext) {
      (Type, Type(is_sub_resource=false, ..)) => {
        let act_ext = ExternSig::Type(
          sig=self.type_sig(idx, use_known=true),
          is_sub_resource=false,
          exported_info=None,
          slot=self.get_local_slot(idx),
        )
        check_extern_subtype(
          a.name,
          act_ext,
          exp_ext,
          Map([]),
          rid_subst,
          bind_val_eq,
          InstantiateArg,
          arena=Some(self.types.slot_arena),
          alloc_rid=Some(() => self.alloc_resource_id()),
          alloc_val_eq_id=Some(() => self.alloc_value_eq_id()),
        )
      }
      (Func, Func(_)) =>
        check_extern_subtype(
          a.name,
          Func(self.func_sig_at(idx)),
          exp_ext,
          Map([]),
          rid_subst,
          bind_val_eq,
          InstantiateArg,
          arena=Some(self.types.slot_arena),
          alloc_rid=Some(() => self.alloc_resource_id()),
          alloc_val_eq_id=Some(() => self.alloc_value_eq_id()),
        )
      (Instance, Instance(exp_inst)) =>
        if self.items.instances.get(idx) is Some(act_inst) {
          check_instance_entry_subtype(
            act_inst,
            exp_inst,
            Map([]),
            rid_subst,
            bind_val_eq,
            InstantiateArg,
            arena=Some(self.types.slot_arena),
            alloc_rid=Some(() => self.alloc_resource_id()),
            alloc_val_eq_id=Some(() => self.alloc_value_eq_id()),
          )
        }
      (Value, Value(..)) => {
        let act_ext = ExternSig::Value(
          sig=self.values.types.get(idx).bind(v => v),
          eq_id=self.values.eq_groups.get(idx),
        )
        check_extern_subtype(
          a.name,
          act_ext,
          exp_ext,
          Map([]),
          rid_subst,
          bind_val_eq,
          InstantiateArg,
          arena=Some(self.types.slot_arena),
          alloc_rid=Some(() => self.alloc_resource_id()),
          alloc_val_eq_id=Some(() => self.alloc_value_eq_id()),
        )
      }
      (Component, Component(exp_comp)) =>
        if self.items.components.get(idx) is Some(act_comp) {
          check_component_subtype(
            act_comp,
            exp_comp,
            ExportAscription,
            exp_outer_subst=rid_subst,
            arena=Some(self.types.slot_arena),
            alloc_rid=Some(() => self.alloc_resource_id()),
            alloc_val_eq_id=Some(() => self.alloc_value_eq_id()),
          ) catch {
            AscribedExportTypeIncompatible =>
              raise ComponentImportTypeMismatch(a.name)
            e => raise e
          }
        }
      _ => ()
    }
  }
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
  let entry = self.items.components
    .get(component_idx)
    .unwrap_or_else(() => ComponentIndexEntry::unknown(1))
  let seen_args : Map[String, Int32] = Map([])

  for a in args {
    if a.sortidx.sort is Core(core_sort) && core_sort != 0x11 {
      raise SectionParseError(5, "unsupported component instantiate arg sort")
    }
    self.check_sortidx(a.sortidx)
    if a.sortidx.sort is Value {
      self.consume_value(a.sortidx.idx, 5)
    }
    if seen_args.get(a.name) is Some(_) {
      raise DuplicateInstantiationArg(a.name)
    }
    seen_args.set(a.name, 1)
    if entry.known && entry.imports.get(a.name) is Some(exp_ext) {
      if exp_ext.sort() != a.sortidx.sort {
        raise ComponentImportTypeMismatch(a.name)
      }
      match exp_ext {
        Instance(req_inst) =>
          check_instance_export_sorts(
            self.items.instances.get(a.sortidx.idx),
            req_inst,
            InstantiateArg,
          )
        CoreModule(req_mod) =>
          if self.core.modules.get(a.sortidx.idx) is Some(actual_mod) {
            check_core_module_entry_subtype(actual_mod, req_mod, InstantiateArg)
          }
        _ => ()
      }
    }
  }

  if entry.known {
    for (name, _) in entry.imports.iter() {
      if seen_args.get(name) is None {
        raise MissingComponentImport(name)
      }
    }
  }

  let rid_subst = self.collect_instantiate_resource_subst(entry, args)
  let eq_group_mapping : Map[Int32, Int32] = Map([])
  self.validate_instantiate_typed_args(entry, args, rid_subst, eq_group_mapping)

  let inst_exports = if entry.known {
    self.seed_fresh_instantiation_resources(entry.exports, rid_subst)
    self.subst_extern_map_for_instantiation(
      entry.exports,
      rid_subst,
      eq_group_mapping,
    )
  } else {
    Map([])
  }
  {
    size: entry.size,
    known: entry.known,
    exports: inst_exports,
    type_indices: None,
    function_indices: None,
    interface_role: Local,
  }
}

///|
fn ComponentScope::inline_export_extern_sig(
  self : ComponentScope,
  sortidx : @component.SortIdx,
  t_idxs : Array[Int32],
  f_idxs : Array[Int32],
) -> (ExternSig, Int32) {
  let idx = sortidx.idx
  match sortidx.sort {
    Type => {
      t_idxs.push(idx)
      let sig = self.type_sig(idx, use_known=true)
      let is_sub_resource = sig is Resource(rid, def_id=_) &&
        self.types.owned_resource_ids.get(rid) == Some(true)
      (
        Type(
          sig~,
          is_sub_resource~,
          exported_info=Some(Existing(idx)),
          slot=self.get_local_slot(idx),
        ),
        1,
      )
    }
    Func => {
      f_idxs.push(idx)
      (Func(self.func_sig_at(idx)), 1)
    }
    Value =>
      (
        Value(
          sig=self.values.types.get(idx).bind(v => v),
          eq_id=self.values.eq_groups.get(idx),
        ),
        1,
      )
    Instance => {
      let sub = self.items.instances
        .get(idx)
        .unwrap_or_else(InstanceIndexEntry::unknown)
      (Instance(sub), sub.size)
    }
    Component => {
      let comp = self.items.components
        .get(idx)
        .unwrap_or_else(() => ComponentIndexEntry::unknown(1))
      (Component(comp), comp.size)
    }
    Core(0x11) => {
      let m = self.core.modules
        .get(idx)
        .unwrap_or_else(CoreModuleIndexEntry::unknown)
      (CoreModule(m), 1)
    }
    other_sort => (Other(other_sort), 1)
  }
}

///|
fn ComponentScope::validate_inline_instance_exports(
  self : ComponentScope,
  inline_exports : Array[@component.InlineExport],
) -> InstanceIndexEntry raise ComponentValidationError {
  let exports : Map[String, ExternSig] = Map([])
  let mut size = 1
  let t_idxs : Array[Int32] = []
  let f_idxs : Array[Int32] = []

  let seen_exports : Map[String, String] = Map([])
  for ex in inline_exports {
    if ex.sortidx.sort is Core(core_sort) && core_sort != 0x11 {
      raise SectionParseError(5, "unsupported component inline export sort")
    }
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
    let key = if self.cfg.wit_names {
      wit_conflict_key(ex.name)
    } else {
      ex.name
    }
    match seen_exports.get(key) {
      Some(prev) =>
        if prev == ex.name {
          raise DuplicateExportName(ex.name)
        } else {
          raise SectionParseError(
            5,
            "export name `\{ex.name}` conflicts with previous name `\{prev}`",
          )
        }
      None => seen_exports.set(key, ex.name)
    }
    let (ext_sig, delta) = self.inline_export_extern_sig(
      ex.sortidx,
      t_idxs,
      f_idxs,
    )
    exports.set(ex.name, ext_sig)
    size = add_type_size(size, delta)
  }

  {
    size,
    known: true,
    exports,
    type_indices: Some(t_idxs),
    function_indices: Some(f_idxs),
    interface_role: Local,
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
    self.items.instances.push(entry)
    self.counts.instance += 1
  }
}
