///|
/// Decode JIT GC reference value to @types.Value
/// JIT GC encoding: null=0, i31=(val<<1)|1, struct/array=gc_ref<<1
fn decode_gc_ref(raw : Int64) -> @types.Value {
  if raw == 0L {
    Null
  } else if (raw & 1L) == 1L {
    // i31: (value << 1) | 1, decode by shifting right
    I31((raw >> 1).to_int())
  } else {
    // Heap reference: gc_ref << 1, decode by shifting right
    // Note: Could be struct or array, we use StructRef as default
    StructRef((raw >> 1).to_int())
  }
}

///|
/// Decode JIT struct reference
fn decode_struct_ref(raw : Int64) -> @types.Value {
  if raw == 0L {
    Null
  } else {
    // gc_ref = raw >> 1 (1-based)
    StructRef((raw >> 1).to_int())
  }
}

///|
/// Decode JIT array reference
fn decode_array_ref(raw : Int64) -> @types.Value {
  if raw == 0L {
    Null
  } else {
    // gc_ref = raw >> 1 (1-based)
    ArrayRef((raw >> 1).to_int())
  }
}

///|
/// Decode JIT i31 reference
fn decode_i31_ref(raw : Int64) -> @types.Value {
  if raw == 0L {
    Null
  } else if (raw & 1L) == 1L {
    // i31: (value << 1) | 1
    I31((raw >> 1).to_int())
  } else {
    // Unexpected: non-i31 value in i31 slot
    Null
  }
}

///|
/// Compare JIT and interpreter execution results
/// Returns (jit_result, interp_result, match)

///|
/// Result of comparing JIT and interpreter execution
struct CompareResult {
  jit_result : Result[Array[@types.Value], String]
  interp_result : Result[Array[@types.Value], String]
  match_ : Bool
}

///|
pub fn compare_result_is_match(result : CompareResult) -> Bool {
  result.match_
}

///|
/// Return whether both execution paths failed with the expected trap text.
pub fn compare_result_errors_contain(
  result : CompareResult,
  expected : String,
) -> Bool {
  match (result.jit_result, result.interp_result) {
    (Err(jit_error), Err(interp_error)) =>
      jit_error.contains(expected) && interp_error.contains(expected)
    _ => false
  }
}

///|
pub impl Show for CompareResult with fn output(self, logger) {
  if self.match_ {
    logger.write_string("matched")
  } else {
    logger.write_string(self.to_string())
  }
}

///|
/// Convert JIT Int64 results to @types.Value using result_types
/// Note: V128 results use 2 Int64 slots (low and high parts)
pub fn jit_results_to_values(
  results : Array[Int64],
  result_types : ArrayView[@types.ValueType],
) -> Array[@types.Value] {
  let values : Array[@types.Value] = []
  let mut slot_idx = 0
  for ty in result_types {
    let value : @types.Value = match ty {
      ContRef
      | RefCont
      | RefContTyped(_)
      | RefNullContTyped(_)
      | NullContRef
      | RefNoCont => {
        let raw = results[slot_idx]
        slot_idx += 1
        @wasmoon_jit.i64_to_value(raw, ty)
      }
      I32 => {
        let raw = results[slot_idx]
        slot_idx += 1
        I32(@types.FromInt64::from_int64_bits(raw))
      }
      I64 => {
        let raw = results[slot_idx]
        slot_idx += 1
        I64(@types.FromInt64::from_int64_bits(raw))
      }
      F32 => {
        let raw = results[slot_idx]
        slot_idx += 1
        F32(@types.FromInt64::from_int64_bits(raw))
      }
      F64 => {
        let raw = results[slot_idx]
        slot_idx += 1
        F64(@types.FromInt64::from_int64_bits(raw))
      }
      // Reference types: JIT null is 0
      FuncRef | RefFunc | RefFuncTyped(_) | RefNullFuncTyped(_) | NullFuncRef => {
        let raw = results[slot_idx]
        slot_idx += 1
        if raw == 0L {
          Null
        } else if raw < 0L {
          FuncRef((-(raw + 1L)).to_int())
        } else {
          FuncRef(raw.to_int())
        }
      }
      ExternRef | RefExtern | NullExternRef => {
        let raw = results[slot_idx]
        slot_idx += 1
        if raw == 0L {
          Null
        } else {
          match @wasmoon_jit.decode_externref(raw) {
            Some(idx) => ExternRef(idx)
            None => ExternRef(raw.to_int())
          }
        }
      }
      // GC reference types - decode using JIT encoding:
      // null = 0, i31 = (value << 1) | 1, struct/array = gc_ref << 1
      AnyRef | NullRef | RefAny | RefEq | RefNullEq => {
        let raw = results[slot_idx]
        slot_idx += 1
        decode_gc_ref(raw)
      }
      ExnRef | NullExnRef => {
        let raw = results[slot_idx]
        slot_idx += 1
        if raw == 0L {
          Null
        } else {
          ExnRef(raw.to_int())
        }
      }
      // GC struct/array reference types
      RefStruct(_) | RefNullStruct(_) | StructRef | RefStructAbs => {
        let raw = results[slot_idx]
        slot_idx += 1
        decode_struct_ref(raw)
      }
      RefArray(_) | RefNullArray(_) | ArrayRef | RefArrayAbs => {
        let raw = results[slot_idx]
        slot_idx += 1
        decode_array_ref(raw)
      }
      RefI31 | RefNullI31 => {
        let raw = results[slot_idx]
        slot_idx += 1
        decode_i31_ref(raw)
      }
      RefNone => {
        slot_idx += 1
        Null
      }
      V128 => {
        // V128 uses 2 slots: low 64 bits and high 64 bits
        let low = results[slot_idx]
        let high = results[slot_idx + 1]
        slot_idx += 2
        V128(@types.int64_pair_to_v128_le(low, high))
      }
    }
    values.push(value)
  }
  values
}

///|
/// Convert @types.Value to Int64 for JIT call with type context
/// Uses JIT encoding for GC types: null=0, i31=(val<<1)|1, struct/array=gc_ref<<1
/// For funcref/externref: null=0
pub fn value_to_jit_arg_typed(
  value : @types.Value,
  ty : @types.ValueType,
) -> Int64 {
  match value {
    ContRef(_) => @wasmoon_jit.value_to_i64(value)
    I32(n) => @types.ToInt64::to_int64_bits(n)
    I64(n) => @types.ToInt64::to_int64_bits(n)
    F32(f) => @types.ToInt64::to_int64_bits(f)
    F64(d) => @types.ToInt64::to_int64_bits(d)
    // Reference types
    FuncRef(idx) =>
      match ty {
        FuncRef
        | RefFunc
        | RefFuncTyped(_)
        | RefNullFuncTyped(_)
        | NullFuncRef => @wasmoon_jit.encode_funcref_idx(idx)
        _ => idx.to_int64()
      }
    ExternRef(idx) =>
      match ty {
        ExternRef | RefExtern | NullExternRef =>
          @wasmoon_jit.encode_externref(idx)
        _ => idx.to_int64()
      }
    ExnRef(idx) => idx.to_int64()
    // GC references: encoding uses 0 for null
    ArrayRef(gc_ref) | StructRef(gc_ref) =>
      @wasmoon_jit.encode_gc_heap_ref(gc_ref)
    I31(n) => (n.to_int64() << 1) | 1L
    Null => 0L
    V128(_) => abort("V128 not yet supported in testsuite")
  }
}

///|
/// Convert a value to the default single-slot JIT argument encoding used without static parameter type context.
/// Typed call sites use static parameter types so values such as V128 can expand to multiple JIT argument slots.
pub fn value_to_jit_arg(value : @types.Value) -> Int64 {
  value_to_jit_arg_typed(value, I64)
}

///|
fn append_jit_arg_slots(
  out : Array[Int64],
  value : @types.Value,
  ty : @types.ValueType,
) -> Unit {
  match (value, ty) {
    (V128(bytes), V128) => {
      out.push(@types.bytes_to_int64_le(bytes, 0))
      out.push(@types.bytes_to_int64_le(bytes, 8))
    }
    _ => out.push(value_to_jit_arg_typed(value, ty))
  }
}

///|
/// Compare two runtime values for equality
pub fn values_equal(actual : @types.Value, expected : @types.Value) -> Bool {
  match (actual, expected) {
    (I32(a), I32(e)) => a == e
    (I64(a), I64(e)) => a == e
    (F32(a), F32(e)) =>
      // Handle NaN comparison
      if a.is_nan() && e.is_nan() {
        true
      } else {
        a.reinterpret_as_uint() == e.reinterpret_as_uint()
      }
    (F64(a), F64(e)) =>
      // Handle NaN comparison
      if a.is_nan() && e.is_nan() {
        true
      } else {
        a.reinterpret_as_uint64() == e.reinterpret_as_uint64()
      }
    (Null, Null) => true
    (FuncRef(a), FuncRef(e)) => a == e
    (ExternRef(a), ExternRef(e)) => a == e
    (V128(a), V128(e)) => a.length() == 16 && a == e
    _ => false
  }
}

///|
/// Compare two Value arrays for equality
pub fn values_array_equal(
  a : Array[@types.Value],
  b : Array[@types.Value],
) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for i in 0..<a.length() {
    if !values_equal(a[i], b[i]) {
      return false
    }
  }
  true
}

///|
/// Run a function with both JIT and interpreter, compare results
/// source: WAT source code (must be a complete module)
/// func_name: name of the exported function to call
/// args: arguments to pass to the function
pub fn compare_jit_interp(
  source : String,
  func_name : String,
  args : Array[@types.Value],
  nova~ : Bool = false,
  osr~ : Bool = false,
) -> CompareResult {
  compare_jit_interp_with_opt_level(source, func_name, args, 0, nova~, osr~)
}

///|
/// Run the interpreter and a JIT compiled at the requested optimization level.
pub fn compare_jit_interp_with_opt_level(
  source : String,
  func_name : String,
  args : Array[@types.Value],
  opt_level : Int32,
  nova~ : Bool = false,
  osr~ : Bool = false,
) -> CompareResult {
  // Parse the WAT source
  let mod_ = @wat.parse(source) catch {
    e => {
      let err = "Failed to parse WAT: \{e}"
      return { jit_result: Err(err), interp_result: Err(err), match_: false, }
    }
  }

  @validator.validate_module(mod_) catch {
    e => {
      let err = "Failed to validate WAT: \{e}"
      return { jit_result: Err(err), interp_result: Err(err), match_: false, }
    }
  }

  // Find the function index by name
  let func_idx = find_func_index_by_name(mod_, func_name)
  guard func_idx is Some(idx) else {
    let err = "Function '\{func_name}' not found"
    return { jit_result: Err(err), interp_result: Err(err), match_: false, }
  }

  // Get function type
  let body_index = idx - @types.count_func_imports(mod_.imports)
  guard body_index >= 0 else {
    let error = "Expected a defined function"
    return { jit_result: Err(error), interp_result: Err(error), match_: false, }
  }
  let func_type_idx = mod_.funcs[body_index]
  let func_type = mod_.validated_func_type_at(func_type_idx)
  let param_types = func_type.params
  let result_types = func_type.results

  // Each backend owns its parsed module graph. Closing an interpreter Store
  // releases arrays retained from that graph, so it must not share them with
  // the subsequent JIT run.
  let interp_mod = @wat.parse(source) catch {
    e => {
      let err = "Failed to parse interpreter WAT: \{e}"
      return { jit_result: Err(err), interp_result: Err(err), match_: false, }
    }
  }
  let interp_result = run_interp(interp_mod, func_name, args)

  // Run JIT
  let jit_result = run_jit_with_opt_level(
    mod_,
    func_name,
    idx,
    args,
    param_types,
    result_types,
    opt_level,
    nova~,
    osr~,
  )

  // Compare results
  let match_ = match (jit_result, interp_result) {
    (Ok(jit_vals), Ok(interp_vals)) => values_array_equal(jit_vals, interp_vals)
    _ => false // Success parity never accepts an error from either engine.
  }
  { jit_result, interp_result, match_, }
}

///|
fn find_func_index_by_name(mod_ : @types.Module, name : String) -> Int32? {
  for exp in mod_.exports {
    if exp.name == name && exp.desc is Func(idx) {
      return Some(idx)
    }
  }
  None
}

///|
fn run_interp(
  mod_ : @types.Module,
  func_name : String,
  args : Array[@types.Value],
) -> Result[Array[@types.Value], String] {
  try {
    // Convert module to binary for parser - need to use the binary encoder
    let linker = @runtime.Linker()
    defer linker.close()
    let store = linker.get_store()
    let instance = @executor.instantiate_with_linker(linker, "test", mod_)
    let result = @executor.call_exported_func(store, instance, func_name, args)
    Ok(result)
  } catch {
    e => Err("Interpreter error: \{e}")
  }
}

///|
pub fn run_jit(
  mod_ : @types.Module,
  func_name : String,
  func_idx : Int32,
  args : Array[@types.Value],
  param_types : ArrayView[@types.ValueType],
  result_types : ArrayView[@types.ValueType],
) -> Result[Array[@types.Value], String] {
  run_jit_with_opt_level(
    mod_, func_name, func_idx, args, param_types, result_types, 0,
  )
}

///|
fn run_jit_with_opt_level(
  mod_ : @types.Module,
  func_name : String,
  func_idx : Int32,
  args : Array[@types.Value],
  param_types : ArrayView[@types.ValueType],
  result_types : ArrayView[@types.ValueType],
  opt_level : Int32,
  nova~ : Bool = false,
  osr~ : Bool = false,
) -> Result[Array[@types.Value], String] {
  func_name |> ignore
  try {
    let store = @runtime.Store::with_c_heap()
    let linker = @runtime.Linker::with_store(store)
    defer linker.close()
    if nova || osr {
      let (instance, ctx) = @core_jit.instantiate_nova(
        store,
        @validator.ValidatedModule::new(mod_),
        linker.build_imports(),
        budget=if osr { Some(1) } else { None },
      )
      defer ctx.close()
      // Instantiation may have already tiered up a loop in the start function.
      let osr_before = ctx.jit_module.nova_osr_count()
      let values = ctx.call_core_func(store, instance, func_idx, args) catch {
        err => return Err(err.to_string())
      }
      let (baseline, optimized) = ctx.jit_module.nova_counts()
      if osr && ctx.jit_module.nova_osr_count() == osr_before {
        return Err("expected an OSR continuation")
      }
      guard baseline > 0 && (osr || optimized == 0) else {
        return Err("expected Nova baseline execution")
      }
      return Ok(values)
    }
    let instance = @executor.instantiate_with_linker(linker, "test", mod_)
    let (artifact, debug_db) = @wasmoon_jit.compile_module_to_jit(
      mod_,
      debug=false,
      dump_on_trap=false,
      opt_level~,
    ) catch {
      err => return Err("\{err}")
    }
    let func_signatures = @wast.build_func_signatures(mod_)
    let resolve_import = @wast.jit_import_resolver(instance, store)
    let loaded = @wasmoon_jit.verify_compiled_jit_artifact(artifact)
    let jm = @jit.JITModule::load_with_import_resolver(
      loaded,
      func_signatures,
      resolve_import,
      function_names=@wasmoon_jit.build_jit_function_names(mod_),
      debug_db~,
    )
    let mut gc_active = false
    defer {
      if gc_active {
        jm.teardown_gc()
      }
      for table_idx in 0..<instance.table_addrs.length() {
        jm.refresh_table_layout(table_idx) |> ignore
      }
      jm.clear_segments()
      jm.close()
    }
    @wast.register_instance_funcrefs_for_jit(jm, instance, store)
    jm.configure_native_fiber_stack_size(1048576L) |> ignore
    let _ = @wast.init_jit_memories_from_store(instance, store, jm) catch {
      error => return Err("JIT memory initialization failed: \{error}")
    }
    let globals_ptr = @wast.init_jit_globals_from_store(instance, store, jm)
    let use_subtype_indirect_check = true
    @wast.bind_instance_tables(instance, store, jm)
    @wast.init_bulk_segments(mod_, jm, instance, store)
    let global_addrs : Array[Int32] = [..instance.global_addrs]
    let table_addrs : Array[Int32] = [..instance.table_addrs]
    let func_addrs : Array[Int32] = [..instance.func_addrs]
    let func_type_indices : Array[Int32] = [..instance.func_type_indices]
    let canonical_type_indices : Array[Int32] = [
      ..instance.canonical_type_indices,
    ]
    let module_types : Array[@types.SubType] = [..mod_.types]
    let module_rec_groups : Array[Int32] = [..mod_.type_rec_groups]
    let jit_context = @wast.JITModuleContext(
      jm, globals_ptr, global_addrs, table_addrs, func_addrs, func_type_indices,
      canonical_type_indices, module_types, module_rec_groups, use_subtype_indirect_check,
    )
    jit_context.install_hostcall_dispatcher(store, instance)
    let c_heap = store.native_heap().unwrap()
    jm.setup_gc(c_heap, module_types, canonical_type_indices, func_type_indices) catch {
      err => return Err("GC setup failed: \{err}")
    }
    gc_active = true
    jm.set_gc_heap(c_heap.get_ptr())
    guard jm.get_func(func_idx) is Some(func) else {
      return Err("JIT function \{func_idx} not loaded")
    }
    let jit_args : Array[Int64] = []
    for i, arg in args {
      guard i < param_types.length() else {
        return Err("too many JIT arguments")
      }
      append_jit_arg_slots(jit_args, arg, param_types[i])
    }
    let raw_results = jm.call_with_context(func, jit_args)
    Ok(jit_results_to_values(raw_results, result_types))
  } catch {
    e => Err("JIT error: \{e}")
  }
}

///|
pub fn current_target_arch() -> @wasmoon_jit.NativeTarget {
  @wasmoon_jit.host_native_target() catch {
    _ => abort("unsupported host target")
  }
}

///|
/// Helper to format CompareResult for display
pub fn CompareResult::to_string(self : CompareResult) -> String {
  let jit_str = match self.jit_result {
    Ok(vals) => format_values(vals)
    Err(e) => "Error: \{e}"
  }
  let interp_str = match self.interp_result {
    Ok(vals) => format_values(vals)
    Err(e) => "Error: \{e}"
  }
  let match_str = if self.match_ { "MATCH" } else { "MISMATCH" }
  (
    $|JIT: \{jit_str}
    $|Interpreter: \{interp_str}
    $|Result: \{match_str}
  )
}

///|
pub fn CompareResult::matched(self : CompareResult) -> Bool {
  self.match_
}

///|
fn format_values(vals : Array[@types.Value]) -> String {
  if vals.is_empty() {
    return "(void)"
  }
  let parts : Array[String] = [ for v in vals => v.to_string() ]
  parts.join(", ")
}

///|
/// Helper to run interpreter only (no JIT comparison)
/// Useful for testing instructions that JIT doesn't fully support yet
pub fn run_interp_only(
  source : String,
  func_name : String,
  args : Array[@types.Value],
) -> Result[Array[@types.Value], String] {
  try {
    let mod_ = @wat.parse(source) catch {
      e => return Err("Failed to parse WAT: \{e}")
    }
    let linker = @runtime.Linker()
    let store = linker.get_store()
    let instance = @executor.instantiate_with_linker(linker, "test", mod_)
    let result = @executor.call_exported_func(store, instance, func_name, args)
    Ok(result)
  } catch {
    e => Err("Interpreter error: \{e}")
  }
}

///|
test "compare_jit_interp: i32 add" {
  let source =
    #|(module
    #|  (func (export "add") (param i32 i32) (result i32)
    #|    (i32.add (local.get 0) (local.get 1))
    #|  )
    #|)
  // Debug: Only run JIT, not interpreter
  let mod_ = @wat.parse(source) catch { _ => abort("parse failed") }
  let func_idx = 0
  let func_type_idx = mod_.funcs[func_idx]
  let func_type = mod_.validated_func_type_at(func_type_idx)
  let param_types = func_type.params
  let result_types = func_type.results
  let args = [@types.Value::I32(3), I32(5)]
  let jit_result = run_jit(
    mod_, "add", func_idx, args, param_types, result_types,
  )
  debug_inspect(jit_result, content="Ok([I32(8)])")
}
