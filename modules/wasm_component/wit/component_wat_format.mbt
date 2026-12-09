///|
/// WAT pretty-printer for WIT-encoded Component Model packages.

///|
fn export_name_to_string(n : @component.ExportName) -> String raise WitError {
  let raw = match n {
    Plain(b) => b
    WithVersion(b, ver) => if ver.is_empty() { b } else { b + b"@" + ver }
  }
  @utf8.decode(raw, ignore_bom=false) catch {
    _ => raise DecodeError("invalid UTF-8 in component export name")
  }
}

///|
fn pp_valtype(v : @component.ValType) -> String {
  match v {
    Prim(p) => p.name()
    TypeIdx(i) => i.to_string()
  }
}

///|
fn pp_functype(sb : StringBuilder, ft : @component.FuncType) -> Unit {
  sb.write_string(if ft.is_async { "(func async" } else { "(func" })
  for p in ft.params {
    sb.write_string(" (param \"" + p.label + "\" " + pp_valtype(p.ty) + ")")
  }
  if ft.result is Some(r) {
    sb.write_string(" (result " + pp_valtype(r) + ")")
  }
  sb.write_string(")")
}

///|
fn pp_typedef(sb : StringBuilder, td : @component.TypeDef) -> Unit {
  match td {
    DefValType(p) => sb.write_string(p.name())
    FuncType(ft) => pp_functype(sb, ft)
    List(t) => sb.write_string("(list " + pp_valtype(t) + ")")
    FixedList(t, len) =>
      sb.write_string("(list " + pp_valtype(t) + " " + len.to_string() + ")")
    MapType(key, value) =>
      sb.write_string("(map " + pp_valtype(key) + " " + pp_valtype(value) + ")")
    Tuple(ts) => {
      sb.write_string("(tuple")
      for t in ts {
        sb.write_string(" " + pp_valtype(t))
      }
      sb.write_string(")")
    }
    Option(t) => sb.write_string("(option " + pp_valtype(t) + ")")
    Result(ok, err) => {
      sb.write_string("(result")
      if ok is Some(v) {
        sb.write_string(" " + pp_valtype(v))
      }
      if err is Some(v) {
        sb.write_string(" (error " + pp_valtype(v) + ")")
      }
      sb.write_string(")")
    }
    Record(fields) => {
      sb.write_string("(record")
      for f in fields {
        sb.write_string(" (field \"" + f.label + "\" " + pp_valtype(f.ty) + ")")
      }
      sb.write_string(")")
    }
    Variant(cases) => {
      sb.write_string("(variant")
      for c in cases {
        match c.ty {
          None => sb.write_string(" (case \"" + c.label + "\")")
          Some(v) =>
            sb.write_string(" (case \"" + c.label + "\" " + pp_valtype(v) + ")")
        }
      }
      sb.write_string(")")
    }
    Flags(xs) => {
      sb.write_string("(flags")
      for x in xs {
        sb.write_string(" \"" + x + "\"")
      }
      sb.write_string(")")
    }
    Enum(xs) => {
      sb.write_string("(enum")
      for x in xs {
        sb.write_string(" \"" + x + "\"")
      }
      sb.write_string(")")
    }
    Own(ti) => sb.write_string("(own " + ti.to_string() + ")")
    Borrow(ti) => sb.write_string("(borrow " + ti.to_string() + ")")
    Future(t) =>
      match t {
        None => sb.write_string("(future)")
        Some(v) => sb.write_string("(future " + pp_valtype(v) + ")")
      }
    Stream(t) =>
      match t {
        None => sb.write_string("(stream)")
        Some(v) => sb.write_string("(stream " + pp_valtype(v) + ")")
      }
    ResourceType(_, rep, _, _) => {
      let rep_str = match rep {
        0x7f => "i32"
        0x7e => "i64"
        _ => rep.to_string()
      }
      sb.write_string("(resource (rep " + rep_str + "))")
    }
    InstanceTypeEmpty => sb.write_string("(instance)")
    InstanceType(decls) => {
      sb.write_string("(instance\n")
      for d in decls {
        pp_instancedecl(sb, "  ", d)
      }
      sb.write_string(")")
    }
    ComponentType(decls) => {
      sb.write_string("(component\n")
      for d in decls {
        pp_componentdecl(sb, "  ", d)
      }
      sb.write_string(")")
    }
  }
}

///|
fn pp_externdesc(sb : StringBuilder, desc : @component.ExternDesc) -> Unit {
  match desc {
    FuncType(ti) => sb.write_string("(func (type " + ti.to_string() + "))")
    Type(Eq(ti)) => sb.write_string("(type (eq " + ti.to_string() + "))")
    Type(SubResource) => sb.write_string("(type (sub resource))")
    InstanceType(ti) =>
      sb.write_string("(instance (type " + ti.to_string() + "))")
    ComponentType(ti) =>
      sb.write_string("(component (type " + ti.to_string() + "))")
    Value(_) => sb.write_string("(value)")
    CoreModuleType(_) => sb.write_string("(core module)")
  }
}

///|
fn pp_componentdecl(
  sb : StringBuilder,
  indent : String,
  d : @component.ComponentDecl,
) -> Unit {
  let type_kind = @component.Sort::Type.to_decl_alias_kind()
  sb.write_string(indent)
  match d {
    Type(td) => {
      sb.write_string("(type ")
      pp_typedef(sb, td)
      sb.write_string(")\n")
    }
    Import(name, _, desc) => {
      sb.write_string("(import \"" + name + "\" ")
      pp_externdesc(sb, desc)
      sb.write_string(")\n")
    }
    Export(name, _, desc) => {
      sb.write_string("(export \"" + name + "\" ")
      pp_externdesc(sb, desc)
      sb.write_string(")\n")
    }
    AliasInstanceExport(kind, inst, name) =>
      if kind == type_kind {
        sb.write_string(
          "(alias export " + inst.to_string() + " \"" + name + "\" (type))\n",
        )
      } else {
        sb.write_string(
          "(; unsupported alias-export kind=" + kind.to_string() + " ;)\n",
        )
      }
    AliasOuter(kind, count, idx) =>
      if kind == type_kind {
        sb.write_string(
          "(alias outer " +
          count.to_string() +
          " " +
          idx.to_string() +
          " (type))\n",
        )
      } else {
        sb.write_string(
          "(; unsupported alias-outer kind=" + kind.to_string() + " ;)\n",
        )
      }
    CoreType(_) => sb.write_string("(; core type omitted ;)\n")
  }
}

///|
fn pp_instancedecl(
  sb : StringBuilder,
  indent : String,
  d : @component.InstanceDecl,
) -> Unit {
  let type_kind = @component.Sort::Type.to_decl_alias_kind()
  sb.write_string(indent)
  match d {
    Type(td) => {
      sb.write_string("(type ")
      pp_typedef(sb, td)
      sb.write_string(")\n")
    }
    Export(name, _, desc) => {
      sb.write_string("(export \"" + name + "\" ")
      pp_externdesc(sb, desc)
      sb.write_string(")\n")
    }
    AliasOuter(kind, count, idx) =>
      if kind == type_kind {
        sb.write_string(
          "(alias outer " +
          count.to_string() +
          " " +
          idx.to_string() +
          " (type))\n",
        )
      } else {
        sb.write_string(
          "(; unsupported alias-outer kind=" + kind.to_string() + " ;)\n",
        )
      }
    AliasInstanceExport(kind, inst, name) =>
      if kind == type_kind {
        sb.write_string(
          "(alias export " + inst.to_string() + " \"" + name + "\" (type))\n",
        )
      } else {
        sb.write_string(
          "(; unsupported alias-export kind=" + kind.to_string() + " ;)\n",
        )
      }
    CoreType(_) => sb.write_string("(; core type omitted ;)\n")
  }
}

///|
pub fn format_wit_component_wat(res : ResolveResult) -> String raise WitError {
  let bytes = encode_wit_component_wasm(res)
  let c = @component.parse_component(bytes) catch {
    e => raise DecodeError("parsing encoded component: " + e.to_string())
  }
  let sb = StringBuilder::StringBuilder()
  sb.write_string("(component\n")
  let mut running_type_idx = 0
  for sec in c.sections {
    match sec {
      Type(defs) =>
        for td in defs {
          sb.write_string("  (type (;")
          sb.write_string(running_type_idx.to_string())
          sb.write_string(";) ")
          pp_typedef(sb, td)
          sb.write_string(")\n")
          running_type_idx += 1
        }
      Import(imps) =>
        for imp in imps {
          if imp.desc is Type(_) {
            running_type_idx += 1
          }
        }
      Alias(aliases) =>
        for a in aliases {
          if a.sort is Type {
            running_type_idx += 1
          }
        }
      Export(exps) =>
        for e in exps {
          let name = export_name_to_string(e.name)
          match e.sortidx.sort {
            Type => {
              sb.write_string(
                "  (export \"" +
                name +
                "\" (type " +
                e.sortidx.idx.to_string() +
                "))\n",
              )
              running_type_idx += 1
            }
            _ =>
              sb.write_string(
                "  (; export \"" + name + "\" of non-type sort omitted ;)\n",
              )
          }
        }
      _ => ()
    }
  }
  sb.write_string(")\n")
  sb.to_string()
}
