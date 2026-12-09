///|
/// Unified subtyping for core modules, component instances, and components
/// across both Section 5 instantiation and Section 11 export ascription.

///|
priv enum SubtypeErrorMode {
  ExportAscription
  InstantiateArg
}

///|
fn mismatch_error_for_mode(
  label : String,
  mode : SubtypeErrorMode,
) -> ComponentValidationError {
  match mode {
    ExportAscription => AscribedExportTypeIncompatible
    InstantiateArg => ComponentImportTypeMismatch(label)
  }
}

///|
fn missing_export_error_for_mode(
  name : String,
  mode : SubtypeErrorMode,
) -> ComponentValidationError {
  match mode {
    ExportAscription => AscribedExportTypeIncompatible
    InstantiateArg => MissingExpectedExport(name)
  }
}

///|
fn expected_resource_error_for_mode(
  mode : SubtypeErrorMode,
) -> ComponentValidationError {
  match mode {
    ExportAscription => AscribedExportTypeIncompatible
    InstantiateArg =>
      SectionParseError(5, "expected resource, found defined type")
  }
}

///|
fn raise_type_sig_mismatch(
  expected : TypeSig,
  actual : TypeSig,
  label : String,
  mode : SubtypeErrorMode,
) -> Unit raise ComponentValidationError {
  match mode {
    ExportAscription => raise AscribedExportTypeIncompatible
    InstantiateArg =>
      match (expected, actual) {
        (Resource(_), Resource(_)) =>
          raise SectionParseError(5, "resource types are not the same")
        (Resource(_), _) =>
          raise SectionParseError(5, "expected resource, found defined type")
        (_, Resource(_)) =>
          raise SectionParseError(5, "expected defined type, found resource")
        _ =>
          if type_sig_has_resource_mismatch(expected, actual) {
            raise SectionParseError(5, "resource types are not the same")
          } else {
            raise ComponentImportTypeMismatch(label)
          }
      }
  }
}

///|
fn raise_func_sig_mismatch(
  expected : FuncSigShape,
  actual : FuncSigShape,
  mode : SubtypeErrorMode,
) -> Unit raise ComponentValidationError {
  match mode {
    ExportAscription => raise AscribedExportTypeIncompatible
    InstantiateArg =>
      if funcsig_has_resource_mismatch(expected, actual) {
        raise SectionParseError(5, "resource types are not the same")
      } else {
        raise ComponentImportTypeMismatch("function")
      }
  }
}

///|
fn raise_value_sig_mismatch(
  expected : TypeSig,
  actual : TypeSig,
  vname : String,
  mode : SubtypeErrorMode,
) -> Unit raise ComponentValidationError {
  match mode {
    ExportAscription => raise AscribedExportTypeIncompatible
    InstantiateArg =>
      if type_sig_has_resource_mismatch(expected, actual) {
        raise SectionParseError(5, "resource types are not the same")
      } else {
        raise ComponentImportTypeMismatch("value \{vname}")
      }
  }
}

///|
fn limits_import_compatible(
  expected : @types.Limits,
  provided : @types.Limits,
) -> Bool {
  if provided.min < expected.min {
    return false
  }
  match expected.max {
    None => true
    Some(emax) =>
      match provided.max {
        Some(pmax) => pmax <= emax
        None => false
      }
  }
}

///|
fn core_func_entry_compatible(
  expected : CoreFuncEntry,
  provided : CoreFuncEntry,
) -> Bool {
  if expected.ft == provided.ft &&
    expected.subtypes.is_empty() &&
    provided.subtypes.is_empty() {
    return true
  }
  let dummy = @types.SubType::func([], [])
  let provided_types : Array[@types.SubType] = [
    for entry in provided.subtypes => entry.unwrap_or(dummy)
  ]
  let expected_types : Array[@types.SubType] = [
    for entry in expected.subtypes => entry.unwrap_or(dummy)
  ]
  let provided_idx = provided_types.length()
  provided_types.push(@types.SubType::from_func(provided.ft))
  let expected_idx = expected_types.length()
  expected_types.push(@types.SubType::from_func(expected.ft))
  @types.SubtypingContext::cross_module(provided_types, expected_types).is_subtype(
    provided_idx, expected_idx,
  )
}

///|
fn core_import_compatible(
  expected : CoreExternType,
  provided : CoreExternType,
) -> Bool {
  match (expected, provided) {
    (Func(a), Func(b)) => core_func_entry_compatible(a, b)
    (Tag(a), Tag(b)) => a == b
    (Global(a), Global(b)) => a == b
    (Table(a), Table(b)) =>
      a.elem_type == b.elem_type &&
      a.is_table64 == b.is_table64 &&
      limits_import_compatible(a.limits, b.limits)
    (Memory(a), Memory(b)) =>
      a.is_memory64 == b.is_memory64 &&
      a.is_shared == b.is_shared &&
      a.page_size_log2 == b.page_size_log2 &&
      limits_import_compatible(a.limits, b.limits)
    _ => false
  }
}

///|
fn check_core_module_entry_subtype(
  actual : CoreModuleIndexEntry,
  expected : CoreModuleIndexEntry,
  mode : SubtypeErrorMode,
) -> Unit raise ComponentValidationError {
  if expected.export_kinds is Some(exp_kinds) &&
    actual.export_kinds is Some(act_kinds) {
    for (ename, exp_kind) in exp_kinds.iter() {
      match act_kinds.get(ename) {
        Some(act_kind) =>
          if act_kind != exp_kind {
            raise mismatch_error_for_mode("export \{ename}", mode)
          }
        None => raise missing_export_error_for_mode(ename, mode)
      }
    }
  }
  if expected.export_types is Some(exp_types) &&
    actual.export_types is Some(act_types) {
    for (ename, exp_ty) in exp_types.iter() {
      if act_types.get(ename) is Some(act_ty) &&
        !core_import_compatible(exp_ty, act_ty) {
        raise mismatch_error_for_mode("export \{ename}", mode)
      }
    }
  }
  if actual.import_signature() is Some(act_imports) &&
    expected.import_signature() is Some(exp_imports) {
    for (ikey, act_ty) in act_imports.iter() {
      match exp_imports.get(ikey) {
        Some(exp_ty) =>
          if !core_import_compatible(act_ty, exp_ty) {
            raise mismatch_error_for_mode("import \{ikey}", mode)
          }
        None => raise mismatch_error_for_mode("import \{ikey}", mode)
      }
    }
  }
}

///|
fn type_sig_subst_resources(
  sig : TypeSig,
  subst : Map[Int32, Int32],
) -> TypeSig {
  if subst.is_empty() {
    return sig
  }
  match sig {
    Prim(p) => Prim(p)
    Tuple(xs) => Tuple(xs.map(x => type_sig_subst_resources(x, subst)))
    Record(fs, def_id~) =>
      Record(
        def_id=subst.get(def_id).unwrap_or(def_id),
        fs.map(f => { name: f.name, ty: type_sig_subst_resources(f.ty, subst), }),
      )
    Variant(cs, def_id~) =>
      Variant(
        def_id=subst.get(def_id).unwrap_or(def_id),
        cs.map(c => {
          name: c.name,
          ty: c.ty.map(t => type_sig_subst_resources(t, subst)),
        }),
      )
    Option(v) => Option(type_sig_subst_resources(v, subst))
    Result(ok, err) =>
      Result(
        ok.map(v => type_sig_subst_resources(v, subst)),
        err.map(v => type_sig_subst_resources(v, subst)),
      )
    List(v) => List(type_sig_subst_resources(v, subst))
    FixedList(v, len) => FixedList(type_sig_subst_resources(v, subst), len)
    MapType(k, v) =>
      MapType(
        type_sig_subst_resources(k, subst),
        type_sig_subst_resources(v, subst),
      )
    Future(v) => Future(v.map(inner => type_sig_subst_resources(inner, subst)))
    Stream(v) => Stream(v.map(inner => type_sig_subst_resources(inner, subst)))
    Flags(labels, def_id~) =>
      Flags(def_id=subst.get(def_id).unwrap_or(def_id), labels)
    Enum(labels, def_id~) =>
      Enum(def_id=subst.get(def_id).unwrap_or(def_id), labels)
    Resource(rid) => Resource(subst.get(rid).unwrap_or(rid))
    Own(rid) => Own(subst.get(rid).unwrap_or(rid))
    Borrow(rid) => Borrow(subst.get(rid).unwrap_or(rid))
    Other => Other
  }
}

///|
fn record_instantiate_defined_type_subst(
  expected : TypeSig,
  actual : TypeSig,
  subst : Map[Int32, Int32],
) -> Unit {
  match (expected, actual) {
    (Tuple(xs), Tuple(ys)) =>
      if xs.length() == ys.length() {
        for i in 0..<xs.length() {
          record_instantiate_defined_type_subst(xs[i], ys[i], subst)
        }
      }
    (Record(fx, def_id=dx), Record(fy, def_id=dy)) => {
      if subst.get(dx) is None {
        subst.set(dx, dy)
      }
      if fx.length() == fy.length() {
        for i in 0..<fx.length() {
          record_instantiate_defined_type_subst(fx[i].ty, fy[i].ty, subst)
        }
      }
    }
    (Variant(cx, def_id=dx), Variant(cy, def_id=dy)) => {
      if subst.get(dx) is None {
        subst.set(dx, dy)
      }
      if cx.length() == cy.length() {
        for i in 0..<cx.length() {
          if (cx[i].ty, cy[i].ty) is (Some(tx), Some(ty)) {
            record_instantiate_defined_type_subst(tx, ty, subst)
          }
        }
      }
    }
    (Flags(_, def_id=dx), Flags(_, def_id=dy))
    | (Enum(_, def_id=dx), Enum(_, def_id=dy)) =>
      if subst.get(dx) is None {
        subst.set(dx, dy)
      }
    (Option(x), Option(y))
    | (List(x), List(y))
    | (FixedList(x, _), FixedList(y, _))
    | (Future(Some(x)), Future(Some(y)))
    | (Stream(Some(x)), Stream(Some(y))) =>
      record_instantiate_defined_type_subst(x, y, subst)
    (Result(ox, ex), Result(oy, ey)) => {
      if (ox, oy) is (Some(x), Some(y)) {
        record_instantiate_defined_type_subst(x, y, subst)
      }
      if (ex, ey) is (Some(x), Some(y)) {
        record_instantiate_defined_type_subst(x, y, subst)
      }
    }
    (MapType(kx, vx), MapType(ky, vy)) => {
      record_instantiate_defined_type_subst(kx, ky, subst)
      record_instantiate_defined_type_subst(vx, vy, subst)
    }
    _ => ()
  }
}

///|
fn record_instantiate_instance_defined_type_subst(
  sub_inst : InstanceIndexEntry?,
  super_inst : InstanceIndexEntry,
  subst : Map[Int32, Int32],
) -> Unit {
  guard sub_inst is Some(act) else { return }
  for (ename, super_ext) in super_inst.exports.iter() {
    match (super_ext, act.exports.get(ename)) {
      (Type(sig=exp_sig, is_sub_resource=false, ..), Some(Type(sig=act_sig, ..))
      ) => record_instantiate_defined_type_subst(exp_sig, act_sig, subst)
      (Instance(exp_child), Some(Instance(act_child))) =>
        record_instantiate_instance_defined_type_subst(
          Some(act_child),
          exp_child,
          subst,
        )
      _ => ()
    }
  }
}

///|
fn type_sig_has_resource_mismatch(expected : TypeSig, actual : TypeSig) -> Bool {
  match (expected, actual) {
    (Resource(a), Resource(b)) => a != b
    (Own(a), Own(b)) | (Borrow(a), Borrow(b)) => a != b
    (Own(_), Borrow(_)) | (Borrow(_), Own(_)) => true
    (Tuple(xs), Tuple(ys)) =>
      xs.length() == ys.length() &&
      ({
        let mut mismatch = false
        for i in 0..<xs.length() {
          if xs[i] != ys[i] && type_sig_has_resource_mismatch(xs[i], ys[i]) {
            mismatch = true
            break
          }
        }
        mismatch
      })
    (Record(xs, def_id=_), Record(ys, def_id=_)) =>
      xs.length() == ys.length() &&
      ({
        let mut mismatch = false
        for i in 0..<xs.length() {
          if xs[i].ty != ys[i].ty &&
            type_sig_has_resource_mismatch(xs[i].ty, ys[i].ty) {
            mismatch = true
            break
          }
        }
        mismatch
      })
    (Variant(xs, def_id=_), Variant(ys, def_id=_)) =>
      xs.length() == ys.length() &&
      ({
        let mut mismatch = false
        for i in 0..<xs.length() {
          if xs[i].ty != ys[i].ty &&
            (xs[i].ty, ys[i].ty) is (Some(a2), Some(b2)) &&
            type_sig_has_resource_mismatch(a2, b2) {
            mismatch = true
            break
          }
        }
        mismatch
      })
    (Option(a), Option(b)) | (List(a), List(b)) =>
      a != b && type_sig_has_resource_mismatch(a, b)
    (FixedList(a, len_a), FixedList(b, len_b)) =>
      len_a == len_b && a != b && type_sig_has_resource_mismatch(a, b)
    (MapType(ak, av), MapType(bk, bv)) =>
      (ak != bk && type_sig_has_resource_mismatch(ak, bk)) ||
      (av != bv && type_sig_has_resource_mismatch(av, bv))
    (Future(Some(a)), Future(Some(b))) | (Stream(Some(a)), Stream(Some(b))) =>
      a != b && type_sig_has_resource_mismatch(a, b)
    (Result(a1, a2), Result(b1, b2)) =>
      (
        a1 != b1 &&
        (a1, b1) is (Some(x), Some(y)) &&
        type_sig_has_resource_mismatch(x, y)
      ) ||
      (
        a2 != b2 &&
        (a2, b2) is (Some(x2), Some(y2)) &&
        type_sig_has_resource_mismatch(x2, y2)
      )
    _ => false
  }
}

///|
fn funcsig_subst_resources(
  sig : FuncSigShape,
  subst : Map[Int32, Int32],
) -> FuncSigShape {
  if subst.is_empty() {
    return sig
  }
  {
    is_async: sig.is_async,
    params: sig.params.map(p => {
      name: p.name,
      ty: type_sig_subst_resources(p.ty, subst),
    }),
    result: sig.result.map(r => type_sig_subst_resources(r, subst)),
  }
}

///|
fn funcsig_has_resource_mismatch(
  expected : FuncSigShape,
  actual : FuncSigShape,
) -> Bool {
  if expected.params.length() != actual.params.length() {
    return false
  }
  for i in 0..<expected.params.length() {
    let a = expected.params[i].ty
    let b = actual.params[i].ty
    if a != b && type_sig_has_resource_mismatch(a, b) {
      return true
    }
  }
  match (expected.result, actual.result) {
    (Some(a), Some(b)) => a != b && type_sig_has_resource_mismatch(a, b)
    _ => false
  }
}

///|
fn check_instance_export_sorts(
  actual : InstanceIndexEntry?,
  expected : InstanceIndexEntry,
  mode : SubtypeErrorMode,
) -> Unit raise ComponentValidationError {
  guard expected.known else { return }
  guard actual is Some(act) && act.known else { return }
  for (name, exp_ext) in expected.exports.iter() {
    match act.exports.get(name) {
      Some(act_ext) =>
        if act_ext.sort() != exp_ext.sort() {
          raise mismatch_error_for_mode("export \{name}", mode)
        } else if (act_ext, exp_ext)
          is (Instance(act_child), Instance(exp_child)) {
          check_instance_export_sorts(Some(act_child), exp_child, mode)
        }
      None => raise missing_export_error_for_mode(name, mode)
    }
  }
}

///|
fn collect_instance_subresource_subst(
  sub_inst : InstanceIndexEntry?,
  super_inst : InstanceIndexEntry,
  sub_pre_subst : Map[Int32, Int32],
  super_to_sub_rid : Map[Int32, Int32],
  mode : SubtypeErrorMode,
) -> Unit raise ComponentValidationError {
  for (ename, super_ext) in super_inst.exports.iter() {
    match super_ext {
      Type(sig=Resource(super_rid), is_sub_resource=true, ..) =>
        match sub_inst.bind(i => i.exports.get(ename)) {
          Some(Type(sig=sub_sig0, ..)) =>
            match type_sig_subst_resources(sub_sig0, sub_pre_subst) {
              Resource(sub_rid) => super_to_sub_rid.set(super_rid, sub_rid)
              _ => raise expected_resource_error_for_mode(mode)
            }
          Some(_) => raise expected_resource_error_for_mode(mode)
          None =>
            if mode is InstantiateArg ||
              sub_inst.map(i => i.known) == Some(true) {
              raise expected_resource_error_for_mode(mode)
            }
        }
      Instance(super_child) => {
        let sub_child = match sub_inst.bind(i => i.exports.get(ename)) {
          Some(Instance(c)) => Some(c)
          _ => None
        }
        collect_instance_subresource_subst(
          sub_child, super_child, sub_pre_subst, super_to_sub_rid, mode,
        )
      }
      _ => ()
    }
  }
}

///|
fn seed_extern_map_value_eq_ids(
  items : Map[String, ExternSig],
  exp_to_effective_eq : Map[Int32, Int32],
) -> Unit {
  for (_, ext) in items.iter() {
    match ext {
      Value(eq_id=Some(eq_id), ..) => exp_to_effective_eq.set(eq_id, eq_id)
      Instance(inst) =>
        seed_extern_map_value_eq_ids(inst.exports, exp_to_effective_eq)
      _ => ()
    }
  }
}

///|
fn max_extern_map_value_eq_id(
  items : Map[String, ExternSig],
  current_max : Int32,
) -> Int32 {
  let mut hi = current_max
  for (_, ext) in items.iter() {
    match ext {
      Value(eq_id=Some(eq_id), ..) => if eq_id > hi { hi = eq_id }
      Instance(inst) => hi = max_extern_map_value_eq_id(inst.exports, hi)
      _ => ()
    }
  }
  hi
}

///|
fn copy_rid_subst(src : Map[Int32, Int32]) -> Map[Int32, Int32] {
  let out : Map[Int32, Int32] = Map([])
  for (k, v) in src.iter() {
    out.set(k, v)
  }
  out
}

///|
fn compose_rid_subst(
  first : Map[Int32, Int32],
  second : Map[Int32, Int32],
) -> Map[Int32, Int32] {
  if second.is_empty() {
    return first
  }
  if first.is_empty() {
    return copy_rid_subst(second)
  }
  let out = copy_rid_subst(second)
  for (k, v) in first.iter() {
    out.set(k, second.get(v).unwrap_or(v))
  }
  out
}

///|
fn slot_subst_resources(
  slot : ResolvedTypeSlot,
  subst : Map[Int32, Int32],
) -> ResolvedTypeSlot {
  if subst.is_empty() {
    return slot
  }
  {
    ..slot,
    resource_id: slot.resource_id.map(rid => subst.get(rid).unwrap_or(rid)),
    known_sig: slot.known_sig.map(sig => type_sig_subst_resources(sig, subst)),
    rid_subst: compose_rid_subst(slot.rid_subst, subst),
  }
}

///|
fn extern_sig_subst_resources(
  ext : ExternSig,
  subst : Map[Int32, Int32],
) -> ExternSig {
  if subst.is_empty() {
    return ext
  }
  match ext {
    Type(sig~, is_sub_resource~, exported_info~, slot~) =>
      Type(
        sig=type_sig_subst_resources(sig, subst),
        is_sub_resource~,
        exported_info~,
        slot=slot.map(s => slot_subst_resources(s, subst)),
      )
    Func(sig_opt) => Func(sig_opt.map(s => funcsig_subst_resources(s, subst)))
    Value(sig~, eq_id~) =>
      Value(sig=sig.map(s => type_sig_subst_resources(s, subst)), eq_id~)
    Instance(inst) =>
      Instance({
        ..inst,
        exports: extern_map_subst_resources(inst.exports, subst),
      })
    Component(comp) => Component(component_entry_subst_resources(comp, subst))
    CoreModule(m) => CoreModule(m)
    Other(s) => Other(s)
  }
}

///|
fn extern_map_subst_resources(
  items : Map[String, ExternSig],
  subst : Map[Int32, Int32],
) -> Map[String, ExternSig] {
  if subst.is_empty() {
    return items
  }
  let out : Map[String, ExternSig] = Map([])
  for (k, v) in items.iter() {
    out.set(k, extern_sig_subst_resources(v, subst))
  }
  out
}

///|
fn component_entry_subst_resources(
  comp : ComponentIndexEntry,
  subst : Map[Int32, Int32],
) -> ComponentIndexEntry {
  if subst.is_empty() || !comp.known {
    return comp
  }
  {
    ..comp,
    imports: extern_map_subst_resources(comp.imports, subst),
    exports: extern_map_subst_resources(comp.exports, subst),
  }
}

///|
fn check_extern_subtype(
  name : String,
  sub_ext : ExternSig,
  super_ext : ExternSig,
  sub_rid_subst : Map[Int32, Int32],
  super_rid_subst : Map[Int32, Int32],
  on_value_eq : (String, Int32, Int32?) -> Unit raise ComponentValidationError,
  mode : SubtypeErrorMode,
) -> Unit raise ComponentValidationError {
  if sub_ext.sort() != super_ext.sort() {
    raise mismatch_error_for_mode("export \{name}", mode)
  }
  match (sub_ext, super_ext) {
    (Type(sig=sub_sig0, ..), Type(sig=super_sig0, ..)) => {
      let super_sig = type_sig_subst_resources(super_sig0, super_rid_subst)
      let sub_sig = type_sig_subst_resources(sub_sig0, sub_rid_subst)
      if super_sig != Other && sub_sig != Other && sub_sig != super_sig {
        raise_type_sig_mismatch(super_sig, sub_sig, "type \{name}", mode)
      }
    }
    (Func(Some(sub_fsig0)), Func(Some(super_fsig0))) => {
      let super_fsig = funcsig_subst_resources(super_fsig0, super_rid_subst)
      let sub_fsig = funcsig_subst_resources(sub_fsig0, sub_rid_subst)
      if sub_fsig != super_fsig {
        raise_func_sig_mismatch(super_fsig, sub_fsig, mode)
      }
    }
    (
      Value(sig=sub_vsig_opt, eq_id=sub_eq_opt),
      Value(sig=super_vsig_opt, eq_id=super_eq_opt),
    ) => {
      if (sub_vsig_opt, super_vsig_opt) is (Some(sub_vsig0), Some(super_vsig0)) {
        let super_vsig = type_sig_subst_resources(super_vsig0, super_rid_subst)
        let sub_vsig = type_sig_subst_resources(sub_vsig0, sub_rid_subst)
        if super_vsig != Other && sub_vsig != Other && sub_vsig != super_vsig {
          raise_value_sig_mismatch(super_vsig, sub_vsig, name, mode)
        }
      }
      if super_eq_opt is Some(super_eq_id) {
        on_value_eq(name, super_eq_id, sub_eq_opt)
      }
    }
    (Instance(sub_child), Instance(super_child)) =>
      check_instance_entry_subtype(
        sub_child, super_child, sub_rid_subst, super_rid_subst, on_value_eq, mode,
      )
    (Component(sub_comp), Component(super_comp)) =>
      check_component_subtype(
        sub_comp,
        super_comp,
        ExportAscription,
        act_outer_subst=sub_rid_subst,
        exp_outer_subst=super_rid_subst,
      ) catch {
        AscribedExportTypeIncompatible =>
          raise mismatch_error_for_mode("export \{name}", mode)
        e => raise e
      }
    (CoreModule(sub_mod), CoreModule(super_mod)) =>
      check_core_module_entry_subtype(sub_mod, super_mod, mode)
    _ => ()
  }
}

///|
fn check_instance_entry_subtype(
  sub_inst : InstanceIndexEntry,
  super_inst : InstanceIndexEntry,
  sub_rid_subst : Map[Int32, Int32],
  super_rid_subst : Map[Int32, Int32],
  on_value_eq : (String, Int32, Int32?) -> Unit raise ComponentValidationError,
  mode : SubtypeErrorMode,
) -> Unit raise ComponentValidationError {
  guard super_inst.known && sub_inst.known else { return }
  check_instance_export_sorts(Some(sub_inst), super_inst, mode)
  for (name, super_ext) in super_inst.exports.iter() {
    match sub_inst.exports.get(name) {
      Some(sub_ext) =>
        check_extern_subtype(
          name, sub_ext, super_ext, sub_rid_subst, super_rid_subst, on_value_eq,
          mode,
        )
      None => raise missing_export_error_for_mode(name, mode)
    }
  }
}

///|
fn collect_component_import_resources(
  actual : ComponentIndexEntry,
  expected : ComponentIndexEntry,
  exp_pre_subst : Map[Int32, Int32],
  act_to_exp_rid : Map[Int32, Int32],
) -> Unit raise ComponentValidationError {
  for (iname, act_ext) in actual.imports.iter() {
    guard expected.imports.get(iname) is Some(exp_ext) else {
      raise AscribedExportTypeIncompatible
    }
    if act_ext.sort() != exp_ext.sort() {
      raise AscribedExportTypeIncompatible
    }
    match (act_ext, exp_ext) {
      (Type(sig=act_sig, is_sub_resource=true, ..), Type(sig=exp_sig0, ..)) =>
        match (act_sig, type_sig_subst_resources(exp_sig0, exp_pre_subst)) {
          (Resource(act_rid), Resource(exp_rid)) =>
            act_to_exp_rid.set(act_rid, exp_rid)
          (_, Resource(_)) => ()
          _ => raise AscribedExportTypeIncompatible
        }
      (Type(is_sub_resource=false, ..), Type(is_sub_resource=true, ..)) =>
        raise AscribedExportTypeIncompatible
      (Instance(act_inst), Instance(exp_inst)) =>
        collect_instance_subresource_subst(
          Some(exp_inst),
          act_inst,
          exp_pre_subst,
          act_to_exp_rid,
          ExportAscription,
        )
      _ => ()
    }
  }
}

///|
fn collect_component_export_resources(
  actual : ComponentIndexEntry,
  expected : ComponentIndexEntry,
  act_to_exp_rid : Map[Int32, Int32],
  exp_export_to_act_rid : Map[Int32, Int32],
) -> Unit raise ComponentValidationError {
  for (ename, exp_ext) in expected.exports.iter() {
    guard actual.exports.get(ename) is Some(act_ext) else {
      raise AscribedExportTypeIncompatible
    }
    if act_ext.sort() != exp_ext.sort() {
      raise AscribedExportTypeIncompatible
    }
    match (act_ext, exp_ext) {
      (
        Type(sig=act_sig0, ..),
        Type(sig=Resource(exp_rid), is_sub_resource=true, ..),
      ) =>
        match type_sig_subst_resources(act_sig0, act_to_exp_rid) {
          Resource(act_rid1) => exp_export_to_act_rid.set(exp_rid, act_rid1)
          _ => raise AscribedExportTypeIncompatible
        }
      (Instance(act_inst), Instance(exp_inst)) =>
        collect_instance_subresource_subst(
          Some(act_inst),
          exp_inst,
          act_to_exp_rid,
          exp_export_to_act_rid,
          ExportAscription,
        )
      _ => ()
    }
  }
}

///|
fn check_component_subtype(
  actual : ComponentIndexEntry,
  expected : ComponentIndexEntry,
  mode : SubtypeErrorMode,
  act_outer_subst~ : Map[Int32, Int32] = Map([]),
  exp_outer_subst~ : Map[Int32, Int32] = Map([]),
) -> Unit raise ComponentValidationError {
  let check_inner = () => {
    if actual.known && !actual.imports.is_empty() && !expected.known {
      raise AscribedExportTypeIncompatible
    }
    if expected.known && !expected.exports.is_empty() && !actual.known {
      raise AscribedExportTypeIncompatible
    }
    let act_subst = copy_rid_subst(act_outer_subst)
    let exp_subst = copy_rid_subst(exp_outer_subst)
    if actual.known && expected.known {
      collect_component_import_resources(actual, expected, exp_subst, act_subst)
    }

    let act_to_exp_val_eq : Map[Int32, Int32] = Map([])
    let exp_to_effective_eq : Map[Int32, Int32] = Map([])
    let imp_fallback : Ref[Int32] = Ref(-1)
    seed_extern_map_value_eq_ids(expected.imports, exp_to_effective_eq)

    fn bind_import_value_eq(
      _vname : String,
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
        Some(prev) =>
          if prev != exp_eq_id {
            raise AscribedExportTypeIncompatible
          }
      }
    }

    // Contravariant import checks: `expected.imports[iname] <: actual.imports[iname]`.
    if actual.known && expected.known {
      for (iname, act_ext) in actual.imports.iter() {
        guard expected.imports.get(iname) is Some(exp_ext) else {
          raise AscribedExportTypeIncompatible
        }
        check_extern_subtype(
          iname,
          exp_ext,
          act_ext,
          exp_subst,
          act_subst,
          bind_import_value_eq,
          ExportAscription,
        )
      }
    }

    if actual.known && expected.known {
      collect_component_export_resources(actual, expected, act_subst, exp_subst)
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
    hi_eq_id = max_extern_map_value_eq_id(expected.exports, hi_eq_id)
    let next_adapter_eq_id : Ref[Int32] = Ref(hi_eq_id + 1)

    fn check_export_value_eq(
      _vname : String,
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
        Some(bound_id) =>
          if bound_id != effective_act_id {
            raise AscribedExportTypeIncompatible
          }
      }
    }

    // Covariant export checks: `actual.exports[ename] <: expected.exports[ename]`.
    if actual.known && expected.known {
      for (ename, exp_ext) in expected.exports.iter() {
        guard actual.exports.get(ename) is Some(act_ext) else {
          raise AscribedExportTypeIncompatible
        }
        check_extern_subtype(
          ename,
          act_ext,
          exp_ext,
          act_subst,
          exp_subst,
          check_export_value_eq,
          ExportAscription,
        )
      }
    }
  }

  match mode {
    ExportAscription => check_inner()
    InstantiateArg =>
      check_inner() catch {
        AscribedExportTypeIncompatible =>
          raise ComponentImportTypeMismatch("component")
        e => raise e
      }
  }
}
