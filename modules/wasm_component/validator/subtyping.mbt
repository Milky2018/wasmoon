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
fn core_import_compatible(
  expected : CoreExternType,
  provided : CoreExternType,
) -> Bool {
  match (expected, provided) {
    (Func(a), Func(b)) | (Tag(a), Tag(b)) => a == b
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
/// require fewer (or more general) imports than the type describes.
fn check_core_module_import_subtype(
  actual : Map[String, CoreExternType]?,
  expected : Map[String, CoreExternType],
) -> Unit raise ComponentValidationError {
  if actual is Some(map) {
    for kv in map.iter() {
      let (key, actual_ty) = kv
      match expected.get(key) {
        None => raise ComponentImportTypeMismatch("import \{key}")
        Some(expected_ty) =>
          if !core_import_compatible(actual_ty, expected_ty) {
            raise ComponentImportTypeMismatch("import \{key}")
          }
      }
    }
  }
}

///|
fn type_sig_subst_resources(
  sig : TypeSig,
  subst : Map[Int32, Int32],
) -> TypeSig {
  match sig {
    Prim(p) => Prim(p)
    Tuple(xs) => Tuple(xs.map(fn(x) { type_sig_subst_resources(x, subst) }))
    Record(fs) =>
      Record(
        fs.map(fn(f) {
          { name: f.name, ty: type_sig_subst_resources(f.ty, subst), }
        }),
      )
    Variant(cs) =>
      Variant(
        cs.map(fn(c) {
          let ty = match c.ty {
            None => None
            Some(t) => Some(type_sig_subst_resources(t, subst))
          }
          { name: c.name, ty, }
        }),
      )
    Option(v) => Option(type_sig_subst_resources(v, subst))
    Result(ok, err) => {
      let ok2 = ok.map(fn(v) { type_sig_subst_resources(v, subst) })
      let err2 = err.map(fn(v) { type_sig_subst_resources(v, subst) })
      Result(ok2, err2)
    }
    List(v) => List(type_sig_subst_resources(v, subst))
    FixedList(v, len) => FixedList(type_sig_subst_resources(v, subst), len)
    MapType(k, v) =>
      MapType(
        type_sig_subst_resources(k, subst),
        type_sig_subst_resources(v, subst),
      )
    Future(v) =>
      Future(v.map(fn(inner) { type_sig_subst_resources(inner, subst) }))
    Stream(v) =>
      Stream(v.map(fn(inner) { type_sig_subst_resources(inner, subst) }))
    Flags(labels) => Flags(labels)
    Enum(labels) => Enum(labels)
    Resource(rid) =>
      match subst.get(rid) {
        Some(v) => Resource(v)
        None => Resource(rid)
      }
    Own(rid) =>
      match subst.get(rid) {
        Some(v) => Own(v)
        None => Own(rid)
      }
    Borrow(rid) =>
      match subst.get(rid) {
        Some(v) => Borrow(v)
        None => Borrow(rid)
      }
    Other => Other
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
    (Record(xs), Record(ys)) =>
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
    (Variant(xs), Variant(ys)) =>
      xs.length() == ys.length() &&
      ({
        let mut mismatch = false
        for i in 0..<xs.length() {
          let a = xs[i].ty
          let b = ys[i].ty
          if a != b {
            match (a, b) {
              (Some(a2), Some(b2)) =>
                if type_sig_has_resource_mismatch(a2, b2) {
                  mismatch = true
                  break
                }
              _ => ()
            }
          }
        }
        mismatch
      })
    (Option(a), Option(b)) => a != b && type_sig_has_resource_mismatch(a, b)
    (List(a), List(b)) => a != b && type_sig_has_resource_mismatch(a, b)
    (FixedList(a, len_a), FixedList(b, len_b)) =>
      len_a == len_b && a != b && type_sig_has_resource_mismatch(a, b)
    (MapType(ak, av), MapType(bk, bv)) =>
      (ak != bk && type_sig_has_resource_mismatch(ak, bk)) ||
      (av != bv && type_sig_has_resource_mismatch(av, bv))
    (Future(Some(a)), Future(Some(b))) | (Stream(Some(a)), Stream(Some(b))) =>
      a != b && type_sig_has_resource_mismatch(a, b)
    (Result(a1, a2), Result(b1, b2)) => {
      if a1 != b1 {
        match (a1, b1) {
          (Some(x), Some(y)) =>
            if type_sig_has_resource_mismatch(x, y) {
              return true
            }
          _ => ()
        }
      }
      if a2 != b2 {
        match (a2, b2) {
          (Some(x), Some(y)) =>
            if type_sig_has_resource_mismatch(x, y) {
              return true
            }
          _ => ()
        }
      }
      false
    }
    _ => false
  }
}

///|
fn funcsig_subst_resources(
  sig : FuncSigShape,
  subst : Map[Int32, Int32],
) -> FuncSigShape {
  let params : Array[ParamShape] = []
  for p in sig.params {
    params.push({ name: p.name, ty: type_sig_subst_resources(p.ty, subst), })
  }
  let result = match sig.result {
    None => None
    Some(r) => Some(type_sig_subst_resources(r, subst))
  }
  { is_async: sig.is_async, params, result, }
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
    (None, None) => false
    (Some(a), Some(b)) => a != b && type_sig_has_resource_mismatch(a, b)
    _ => false
  }
}

///|
fn check_instance_subtype(
  actual : InstanceSig?,
  expected : InstanceSig,
) -> Unit raise ComponentValidationError {
  if actual is Some(sig) {
    for kv in expected.exports.iter() {
      let (name, expected_sort) = kv
      match sig.exports.get(name) {
        Some(actual_sort) =>
          if actual_sort != expected_sort {
            raise ComponentImportTypeMismatch("export \{name}")
          } else {
            match expected.nested.get(name) {
              Some(expected_child) =>
                match sig.nested.get(name) {
                  Some(actual_child) =>
                    check_instance_subtype(Some(actual_child), expected_child)
                  None => ()
                }
              None => ()
            }
          }
        None => raise MissingExpectedExport(name)
      }
    }
  }
}

///|
fn check_core_module_subtype(
  actual : Map[String, Int32]?,
  expected : Map[String, Int32],
) -> Unit raise ComponentValidationError {
  if actual is Some(map) {
    for kv in expected.iter() {
      let (name, expected_kind) = kv
      match map.get(name) {
        Some(actual_kind) =>
          if actual_kind != expected_kind {
            raise ComponentImportTypeMismatch("export \{name}")
          }
        None => raise MissingExpectedExport(name)
      }
    }
  }
}
