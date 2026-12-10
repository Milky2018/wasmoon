///|
fn core_instance_from_module(
  instance : @runtime.ModuleInstance,
  engine : CoreExecutionEngine,
  debug_name : String,
  may_suspend~ : Bool,
  native_eligible~ : Bool,
) -> CoreInstance {
  let funcs : Map[String, CoreFuncRef] = Map([])
  let tables : Map[String, Int32] = Map([])
  let memories : Map[String, Int32] = Map([])
  let globals : Map[String, Int32] = Map([])
  let tags : Map[String, Int32] = Map([])
  for exp in instance.exports {
    match exp.desc {
      Func(idx) =>
        funcs.set(exp.name, {
          instance,
          func_idx: idx,
          engine,
          debug_name: Some(debug_name),
          may_suspend,
          native_eligible,
        })
      Table(idx) => tables.set(exp.name, instance.table_addrs[idx])
      Memory(idx) => memories.set(exp.name, instance.mem_addrs[idx])
      Global(idx) => globals.set(exp.name, instance.global_addrs[idx])
      Tag(idx) => tags.set(exp.name, instance.tag_addrs[idx])
    }
  }
  { funcs, tables, memories, globals, tags, }
}

///|
fn core_func_ref_type(
  f : CoreFuncRef,
) -> @types.FuncType raise ComponentRuntimeError {
  if f.func_idx < 0 || f.func_idx >= f.instance.func_type_indices.length() {
    raise InvalidCoreFuncIndex(f.func_idx)
  }
  let tyidx = f.instance.func_type_indices[f.func_idx]
  f.instance.validated_func_type_at(tyidx)
}

///|
fn bytes_sub(bytes : Bytes, start : Int32, end : Int32) -> Bytes {
  bytes[start:end].to_owned()
}

///|
fn parse_core_valtype(
  reader : Reader,
) -> @types.ValueType raise ComponentRuntimeError {
  let op = reader.read_u8()
  match op {
    0x7f => I32
    0x7e => I64
    0x7d => F32
    0x7c => F64
    0x7b => V128
    _ => {
      let heap = if op == 0x63 || op == 0x64 {
        @binary.read_s33(reader, Reader::read_u8, () => {
          ImportTypeMismatch("heap type LEB128 out of range")
        })
      } else {
        (op - 128).to_int64()
      }
      if heap >= 0L || heap < -64L {
        raise ImportTypeMismatch("unsupported concrete core heap type: \{heap}")
      }
      match
        @types.ValueType::from_abstract_heap_type(heap.to_int(), op != 0x64) {
        Some(value) => value
        None => raise ImportTypeMismatch("unsupported core heap type: \{heap}")
      }
    }
  }
}

///|
fn parse_limits_u32(
  reader : Reader,
) -> (@types.Limits, Int32) raise ComponentRuntimeError {
  let flags = reader.read_u8() catch {
    e => raise ComponentParseError(e.to_string())
  }
  let min = reader.read_leb_u32() catch {
    e => raise ComponentParseError(e.to_string())
  }
  let max = if (flags & 0x01) != 0 {
    Some(
      reader.read_leb_u32() catch {
        e => raise ComponentParseError(e.to_string())
      },
    )
  } else {
    None
  }
  ({ min: min.to_int64(), max: max.map(fn(x) { x.to_int64() }), }, flags)
}

///|
fn parse_core_functype(
  reader : Reader,
) -> @types.FuncType raise ComponentRuntimeError {
  let form = reader.read_func_type_form() catch {
    e => raise ComponentParseError(e.to_string())
  }
  if form != 0x60 {
    raise ImportTypeMismatch("invalid core functype form")
  }
  let nparams = reader.read_leb_u32() catch {
    e => raise ComponentParseError(e.to_string())
  }
  let params : Array[@types.ValueType] = []
  for _i in 0..<nparams {
    params.push(parse_core_valtype(reader))
  }
  let nresults = reader.read_leb_u32() catch {
    e => raise ComponentParseError(e.to_string())
  }
  let results : Array[@types.ValueType] = []
  for _i in 0..<nresults {
    results.push(parse_core_valtype(reader))
  }
  {
    params: ReadOnlyArray::from_array(params),
    results: ReadOnlyArray::from_array(results),
  }
}

///|
fn parse_core_extern_type_in_moduletype(
  reader : Reader,
  kind : Int32,
  func_types : Array[@types.FuncType],
) -> CoreExternType raise ComponentRuntimeError {
  match kind {
    0x00 => {
      let idx = reader.read_leb_u32() catch {
        e => raise ComponentParseError(e.to_string())
      }
      if idx < 0 || idx >= func_types.length() {
        raise ImportTypeMismatch("invalid module type func index")
      }
      Func(func_types[idx])
    }
    0x01 => {
      let elem = parse_core_valtype(reader)
      let (limits, _flags) = parse_limits_u32(reader)
      Table({ elem_type: elem, limits, is_table64: false, })
    }
    0x02 => {
      let (limits, flags) = parse_limits_u32(reader)
      Memory({
        limits,
        is_memory64: false,
        is_shared: (flags & 0x02) != 0,
        page_size_log2: 16,
      })
    }
    0x03 => {
      let vt = parse_core_valtype(reader)
      let mutability = reader.read_u8() catch {
        e => raise ComponentParseError(e.to_string())
      }
      Global({ value_type: vt, mutable: mutability != 0, })
    }
    0x04 => {
      if reader.read_u8() != 0 {
        raise ImportTypeMismatch("invalid tag attribute")
      }
      let idx = reader.read_leb_u32()
      if idx < 0 ||
        idx >= func_types.length() ||
        !func_types[idx].results.is_empty() {
        raise ImportTypeMismatch("invalid module type tag index")
      }
      Tag(func_types[idx])
    }
    _ => raise ImportTypeMismatch("unsupported module type extern kind")
  }
}

///|
fn parse_core_moduletype_spec(
  core_type : Bytes,
) -> CoreModuleTypeSpec raise ComponentRuntimeError {
  let reader = Reader(core_type)
  let op = reader.read_u8() catch {
    e => raise ComponentParseError(e.to_string())
  }
  if op != 0x50 {
    raise ImportTypeMismatch("expected core module type")
  }
  let ndecls = reader.read_leb_u32() catch {
    e => raise ComponentParseError(e.to_string())
  }
  let func_types : Array[@types.FuncType] = []
  let imports : Map[(String, String), CoreExternType] = Map([])
  let exports : Map[String, CoreExternType] = Map([])
  for _i in 0..<ndecls {
    let tag = reader.read_u8() catch {
      e => raise ComponentParseError(e.to_string())
    }
    match tag {
      0x00 => {
        let mod_name = reader.read_name() catch {
          e => raise ComponentParseError(e.to_string())
        }
        let name = reader.read_name() catch {
          e => raise ComponentParseError(e.to_string())
        }
        let kind = reader.read_u8() catch {
          e => raise ComponentParseError(e.to_string())
        }
        let ty = parse_core_extern_type_in_moduletype(reader, kind, func_types)
        imports.set((mod_name, name), ty)
      }
      0x01 => func_types.push(parse_core_functype(reader))
      0x02 => {
        // alias decl: sort + target + indices (skip)
        (reader.read_u8() catch {
          e => raise ComponentParseError(e.to_string())
        })
        |> ignore
        let target = reader.read_u8() catch {
          e => raise ComponentParseError(e.to_string())
        }
        if target == 0x01 {
          (reader.read_leb_u32() catch {
            e => raise ComponentParseError(e.to_string())
          })
          |> ignore
          (reader.read_leb_u32() catch {
            e => raise ComponentParseError(e.to_string())
          })
          |> ignore
        } else {
          raise ImportTypeMismatch("unsupported module type alias target")
        }
      }
      0x03 => {
        let name = reader.read_name() catch {
          e => raise ComponentParseError(e.to_string())
        }
        let kind = reader.read_u8() catch {
          e => raise ComponentParseError(e.to_string())
        }
        let ty = parse_core_extern_type_in_moduletype(reader, kind, func_types)
        exports.set(name, ty)
      }
      _ => raise ImportTypeMismatch("invalid module type declaration")
    }
  }
  if !reader.is_eof() {
    raise ImportTypeMismatch("invalid module type")
  }
  { imports, exports, }
}
