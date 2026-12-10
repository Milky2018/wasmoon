///|
pub(all) enum CoreExternType {
  Func(@types.FuncType)
  Table(@types.TableType)
  Memory(@types.MemoryType)
  Global(@types.GlobalType)
  Tag(@types.FuncType)
}

///|
pub(all) struct CoreModuleTypeSpec {
  imports : Map[(String, String), CoreExternType]
  exports : Map[String, CoreExternType] // key: "<name>"
}

///|
fn core_extern_kind_name(ty : CoreExternType) -> String {
  match ty {
    Func(_) => "func"
    Table(_) => "table"
    Memory(_) => "memory"
    Global(_) => "global"
    Tag(_) => "tag"
  }
}

///|
fn fmt_valtype(vt : @types.ValueType) -> String {
  match vt {
    I32 => "i32"
    I64 => "i64"
    F32 => "f32"
    F64 => "f64"
    V128 => "v128"
    FuncRef => "funcref"
    ExternRef => "externref"
    _ => "unknown"
  }
}

///|
fn fmt_functype(ft : @types.FuncType) -> String {
  let buf = StringBuilder()
  buf.write_string("(func")
  if ft.params.length() > 0 {
    buf.write_string(" (param")
    for p in ft.params {
      buf.write_string(" ")
      buf.write_string(fmt_valtype(p))
    }
    buf.write_string(")")
  }
  if ft.results.length() > 0 {
    buf.write_string(" (result")
    for r in ft.results {
      buf.write_string(" ")
      buf.write_string(fmt_valtype(r))
    }
    buf.write_string(")")
  }
  buf.write_string(")")
  buf.to_string()
}

///|
fn module_export_type(m : @types.Module, name : String) -> CoreExternType? {
  for e in m.exports {
    if e.name == name {
      match e.desc {
        Func(func_idx) => {
          // `Module.funcs` only contains defined functions. Exported function
          // indices are in the combined (imports + defs) index space.
          let mut imported = 0
          for imp in m.imports {
            match imp.desc {
              Func(tyidx) =>
                if imported == func_idx {
                  return Some(Func(m.validated_func_type_at(tyidx)))
                } else {
                  imported += 1
                }
              _ => ()
            }
          }
          let defined_idx = func_idx - imported
          if defined_idx < 0 || defined_idx >= m.funcs.length() {
            return None
          }
          let tyidx = m.funcs[defined_idx]
          return Some(Func(m.validated_func_type_at(tyidx)))
        }
        Table(table_idx) => {
          let mut imported = 0
          for imp in m.imports {
            match imp.desc {
              Table(tt) =>
                if imported == table_idx {
                  return Some(Table(tt))
                } else {
                  imported += 1
                }
              _ => ()
            }
          }
          let defined_idx = table_idx - imported
          if defined_idx < 0 || defined_idx >= m.tables.length() {
            return None
          }
          return Some(Table(m.tables[defined_idx].type_))
        }
        Memory(mem_idx) => {
          let mut imported = 0
          for imp in m.imports {
            match imp.desc {
              Memory(mt) =>
                if imported == mem_idx {
                  return Some(Memory(mt))
                } else {
                  imported += 1
                }
              _ => ()
            }
          }
          let defined_idx = mem_idx - imported
          if defined_idx < 0 || defined_idx >= m.memories.length() {
            return None
          }
          return Some(Memory(m.memories[defined_idx]))
        }
        Global(global_idx) => {
          let mut imported = 0
          for imp in m.imports {
            match imp.desc {
              Global(gt) =>
                if imported == global_idx {
                  return Some(Global(gt))
                } else {
                  imported += 1
                }
              _ => ()
            }
          }
          let defined_idx = global_idx - imported
          if defined_idx < 0 || defined_idx >= m.globals.length() {
            return None
          }
          return Some(Global(m.globals[defined_idx].type_))
        }
        Tag(tag_idx) => {
          let mut imported = 0
          for imp in m.imports {
            if imp.desc is Tag(type_idx) {
              if imported == tag_idx {
                return m.func_type_at(type_idx).map(ft => Tag(ft))
              }
              imported += 1
            }
          }
          let local_idx = tag_idx - imported
          if local_idx < 0 || local_idx >= m.tags.length() {
            return None
          }
          return m.func_type_at(m.tags[local_idx].type_idx).map(ft => Tag(ft))
        }
      }
    }
  }
  None
}

///|
fn table_import_compatible(
  actual : @types.TableType,
  expected : @types.TableType,
) -> Bool {
  // Imports are contravariant in limits: requiring fewer is a subtype.
  actual.elem_type == expected.elem_type &&
  actual.limits.min <= expected.limits.min
}

///|
fn table_export_compatible(
  actual : @types.TableType,
  expected : @types.TableType,
) -> Bool {
  // Exports are covariant in limits: providing more is a subtype.
  actual.elem_type == expected.elem_type &&
  actual.limits.min >= expected.limits.min
}

///|
fn memory_import_compatible(
  actual : @types.MemoryType,
  expected : @types.MemoryType,
) -> Bool {
  actual.is_memory64 == expected.is_memory64 &&
  actual.is_shared == expected.is_shared &&
  actual.page_size_log2 == expected.page_size_log2 &&
  actual.limits.min <= expected.limits.min
}

///|
fn memory_export_compatible(
  actual : @types.MemoryType,
  expected : @types.MemoryType,
) -> Bool {
  actual.is_memory64 == expected.is_memory64 &&
  actual.is_shared == expected.is_shared &&
  actual.page_size_log2 == expected.page_size_log2 &&
  actual.limits.min >= expected.limits.min
}

///|
pub fn CoreModuleTypeSpec::check(
  self : CoreModuleTypeSpec,
  definition : CoreModuleDefinition,
) -> Unit raise ComponentRuntimeError {
  let actual = match definition {
    HostModule(module_) => module_
    BinaryModule(decoded) => decoded.module_
  }
  // Actual module imports must all be declared in the module type.
  for imp in actual.imports {
    let key = "\{imp.mod_name}::\{imp.name}"
    match self.imports.get((imp.mod_name, imp.name)) {
      None => raise ImportTypeMismatch("module import `\{key}` not defined")
      Some(expected) => {
        let actual_ty : CoreExternType = match imp.desc {
          Func(index) => Func(actual.validated_func_type_at(index))
          Tag(index) =>
            match actual.func_type_at(index) {
              Some(ty) => Tag(ty)
              None =>
                raise ImportTypeMismatch(
                  "module import `\{key}` has the wrong type",
                )
            }
          Table(ty) => Table(ty)
          Memory(ty) => Memory(ty)
          Global(ty) => Global(ty)
        }
        match (expected, actual_ty) {
          (Func(ft1), Func(ft2)) | (Tag(ft1), Tag(ft2)) =>
            if ft1 != ft2 {
              raise ImportTypeMismatch(
                "module import `\{key}` has the wrong type",
              )
            }
          (Global(gt1), Global(gt2)) =>
            if gt1 != gt2 {
              raise ImportTypeMismatch(
                "module import `\{key}` has the wrong type",
              )
            }
          (Table(tt1), Table(tt2)) =>
            if !table_import_compatible(tt2, tt1) {
              raise ImportTypeMismatch(
                "module import `\{key}` has the wrong type",
              )
            }
          (Memory(mt1), Memory(mt2)) =>
            if !memory_import_compatible(mt2, mt1) {
              raise ImportTypeMismatch(
                "module import `\{key}` has the wrong type",
              )
            }
          _ =>
            raise ImportTypeMismatch(
              // For module imports, the module's actual import requirement is
              // the "expected" shape, and the module type describes what was
              // actually specified.
              "expected \{core_extern_kind_name(actual_ty)} found \{core_extern_kind_name(expected)}",
            )
        }
      }
    }
  }
  // Module type exports must all exist in the actual module.
  for (name, expected) in self.exports {
    match module_export_type(actual, name) {
      None => raise ImportTypeMismatch("module export `\{name}` not defined")
      Some(actual_ty) =>
        match (expected, actual_ty) {
          (Func(ft1), Func(ft2)) | (Tag(ft1), Tag(ft2)) =>
            if ft1 != ft2 {
              raise ImportTypeMismatch(
                "export `\{name}` has the wrong type (expected type `\{fmt_functype(ft1)}`, found type `\{fmt_functype(ft2)}`)",
              )
            }
          (Global(gt1), Global(gt2)) =>
            if gt1 != gt2 {
              raise ImportTypeMismatch("export `\{name}` has the wrong type")
            }
          (Table(tt1), Table(tt2)) =>
            if !table_export_compatible(tt2, tt1) {
              raise ImportTypeMismatch("export `\{name}` has the wrong type")
            }
          (Memory(mt1), Memory(mt2)) =>
            if !memory_export_compatible(mt2, mt1) {
              raise ImportTypeMismatch("export `\{name}` has the wrong type")
            }
          _ =>
            raise ImportTypeMismatch(
              "expected \{core_extern_kind_name(expected)} found \{core_extern_kind_name(actual_ty)}",
            )
        }
    }
  }
}

///|
