// Store-bound native execution and state binding.

///|
fn encode_store_heap_ref(store : @runtime.Store, index : Int32) -> Int64 {
  match store.native_heap() {
    Some(heap) => heap.encode_ref_word(index)
    None => @wasmoon_jit.encode_heap_ref(index)
  }
}

///|
fn encode_extern_value(
  idx : Int32,
  store : @runtime.Store,
) -> Int64 raise @runtime.RuntimeError {
  match store.unwrap_extern(ExternRef(idx)) {
    ExternRef(host_idx) => @wasmoon_jit.encode_externref(host_idx)
    I31(value) => @wasmoon_jit.encode_i31(value)
    StructRef(value) | ArrayRef(value) => encode_store_heap_ref(store, value)
    Null => NULL_REF
    _ => raise TypeMismatch
  }
}

///|
fn decode_extern_value(
  raw : Int64,
  store : @runtime.Store,
) -> @types.Value raise @runtime.RuntimeError {
  if raw == NULL_REF {
    Null
  } else if @wasmoon_jit.decode_externref(raw) is Some(idx) {
    ExternRef(idx)
  } else {
    store.wrap_as_extern(decode_gc_value(raw, store))
  }
}

///|
/// Decode JIT GC reference value to @types.Value
/// JIT GC encoding: null=0, i31=(val<<1)|1, struct/array=gc_ref<<1
fn decode_gc_value(raw : Int64, store : @runtime.Store) -> @types.Value {
  if raw == 0L {
    Null
  } else if @wasmoon_jit.decode_externref(raw) is Some(idx) {
    ExternRef(idx)
  } else if (raw & 1L) == 1L {
    // i31: (value << 1) | 1, decode by shifting right
    I31((raw >> 1).to_int())
  } else {
    // Heap reference: encoded as (gc_ref << 1), where gc_ref is 1-based.
    let heap_idx = @wasmoon_jit.decode_heap_ref(raw)
    match store.native_heap() {
      Some(heap) =>
        if heap.is_array(heap_idx) {
          ArrayRef(heap_idx)
        } else {
          StructRef(heap_idx)
        }
      None => StructRef(heap_idx)
    }
  }
}

///|
/// JIT compiler function type - compiles a module to JIT if possible
/// Provided by the main package
pub struct JITCompiler {
  compile_fn : (@types.Module, @runtime.ModuleInstance, @runtime.Store) -> Result[
    JITModuleContext,
    String,
  ]
}

///|
pub fn JITCompiler::JITCompiler(
  compile_fn : (@types.Module, @runtime.ModuleInstance, @runtime.Store) -> Result[
    JITModuleContext,
    String,
  ],
) -> JITCompiler {
  { compile_fn, }
}

///|
/// Exact registry entries owned by one installed JIT module.
struct FuncrefRegistration {
  lease : @runtime.StoreFuncrefRegistration
}

///|
/// Withdraw this module's mappings without disturbing newer replacements.
pub fn FuncrefRegistration::release(self : FuncrefRegistration) -> Unit {
  self.lease.release()
}

///|
fn registered_funcref_ptr(store : @runtime.Store, store_addr : Int32) -> Int64? {
  store.lookup_jit_funcref_ptr(store_addr)
}

///|
fn registered_funcref_store_addr(
  store : @runtime.Store,
  func_ptr : Int64,
) -> Int32? {
  store.lookup_jit_funcref_store_addr(func_ptr)
}

///|
fn store_addr_to_module_func_idx(
  store_addr : Int32,
  instance : @runtime.ModuleInstance,
) -> Int32? {
  for i in 0..<instance.func_addrs.length() {
    if instance.func_addrs[i] == store_addr {
      return Some(i)
    }
  }
  None
}

///|
/// Allocate and initialize the JIT globals array from the runtime store.
///
/// Returns the globals pointer installed into the JIT module, or 0 when the
/// instance has no globals or allocation fails.
pub fn init_jit_globals_from_store(
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  jit_module : @compiled_jit.JITModule,
) -> Int64 raise @runtime.RuntimeError {
  let pending = Map([])
  errdefer discard_global_bindings(pending)
  let address = prepare_jit_globals(instance, store, jit_module, pending)
  // Standalone callers can initialize globals without first binding an instance.
  // Shared funcref cells contain Store addresses, even for local ref.func values.
  if !jit_module.has_callable_metadata() {
    for global_addr in instance.global_addrs {
      match store.get_global(global_addr).get_type().value_type {
        FuncRef | RefFunc | RefFuncTyped(_) | RefNullFuncTyped(_) => {
          register_instance_funcrefs_for_jit(jit_module, instance, store)
          break
        }
        _ => ()
      }
    }
  }
  publish_global_bindings(pending)
  address
}

///|
fn publish_global_bindings(
  pending : Map[Int32, (@runtime.GlobalInstance, @runtime.NativeGlobalStorage)],
) -> Unit {
  for _, pair in pending {
    pair.0.bind_storage(pair.1)
  }
}

///|
fn discard_global_bindings(
  pending : Map[Int32, (@runtime.GlobalInstance, @runtime.NativeGlobalStorage)],
) -> Unit {
  for _, pair in pending {
    (pair.1.binding.release)()
  }
}

///|
fn prepare_jit_globals(
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  jit_module : @compiled_jit.JITModule,
  pending : Map[Int32, (@runtime.GlobalInstance, @runtime.NativeGlobalStorage)],
) -> Int64 raise @runtime.RuntimeError {
  store.check_instance(instance)
  if jit_module.has_callable_metadata() {
    let types = instance.types[:].to_owned()
    let canonical = instance.canonical_type_indices[:].to_owned()
    let functions = instance.func_type_indices[:].to_owned()
    try {
      match store.native_heap() {
        Some(heap) => jit_module.setup_gc(heap, types, canonical, functions)
        None => jit_module.setup_reference_metadata(types, canonical, functions)
      }
    } catch {
      error => raise LinkErrorDetail("native reference metadata: \{error}")
    }
  }
  let count = instance.global_addrs.length()
  if count == 0 {
    jit_module.bind_globals([]) |> ignore
    return 0L
  }
  let owners : Array[FixedArray[Int64]] = []
  let pointers = FixedArray::make(count, 0L)
  for i, global_addr in instance.global_addrs {
    let global = store.get_global(global_addr)
    if pending.get(global_addr) is Some((_, state)) {
      pointers[i] = state.binding.address
      continue
    }
    let state = match global.native_storage() {
      Some(state) => state
      None => {
        let state = store.prepare_native_global(global)
        pending[global_addr] = (global, state)
        state
      }
    }
    if state.words is Some(words) {
      owners.push(words)
    }
    pointers[i] = state.binding.address
  }
  jit_module.bind_globals(pointers, owners~)
}

///|
pub fn register_instance_funcrefs_for_jit(
  jit_module : @compiled_jit.JITModule,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
) -> Unit raise @runtime.RuntimeError {
  store.check_instance(instance)
  register_owned_instance_funcrefs_for_jit(jit_module, instance, store)
  |> ignore
}

///|
/// Register one module's mappings and return the capability that withdraws
/// exactly those mappings when the module is released.
pub fn register_owned_instance_funcrefs_for_jit(
  jit_module : @compiled_jit.JITModule,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
) -> FuncrefRegistration raise @runtime.RuntimeError {
  let registration = register_pending_funcrefs(jit_module, instance, store)
  errdefer registration.release()
  store.native_callable_registry() |> ignore
  store.check_instance(instance)
  jit_module.own_store_registration(store, registration.lease)
  registration
}

///|
fn register_pending_funcrefs(
  jit_module : @compiled_jit.JITModule,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
) -> FuncrefRegistration raise @runtime.RuntimeError {
  store.check_instance(instance)
  let entries : Array[@runtime.StoreFuncrefEntry] = []
  let mut has_lazy_candidates = false
  for i, store_addr in instance.func_addrs {
    let func_ptr = jit_module.get_func_ptr(i)
    if store_addr >= 0 {
      if func_ptr != 0L {
        entries.push(StoreFuncrefEntry(store_addr~, func_ptr~))
      } else {
        has_lazy_candidates = true
      }
    }
  }
  let lazy_resolve : ((Int32) -> Int64)? = if !has_lazy_candidates {
    None
  } else {
    Some(fn(target_store_addr) {
      match store_addr_to_module_func_idx(target_store_addr, instance) {
        Some(func_idx) => jit_module.ensure_callable_ptr(func_idx)
        None => 0L
      }
    })
  }
  jit_module.set_exception_arena(store.native_execution.exceptions())
  for tag in 0..<store.counts().tags {
    guard (Some(store.get_tag_type(tag)) catch { _ => None }) is Some(signature) else {
      continue
    }
    store.native_execution.exceptions().define_tag(tag, signature.params)
    |> ignore
  }
  let local_types = store.native_type_indices(instance)
  if store.native_callable_registry() is Some(registry) {
    jit_module.bind_callable_registry(
      registry,
      local_types,
      instance.tag_addrs[:].to_owned(),
      functions=instance.func_addrs[:].to_owned(),
    )
  }
  store.check_instance(instance)
  { lease: store.register_jit_funcrefs(entries, lazy_resolve~), }
}

///|
/// Collect all known funcref executable pointers and their function type indices.
/// Used to build a store-wide GC funcref/type view for cross-module indirect calls.
pub fn collect_registered_funcref_entries(
  store : @runtime.Store,
) -> Array[(Int64, Int32)] {
  let entries : Array[(Int64, Int32)] = []
  for entry in store.jit_funcref_entries() {
    let func_ptr = entry.func_ptr
    let store_addr = entry.store_addr
    if func_ptr == 0L {
      continue
    }
    if store_addr < 0 || store_addr >= store.counts().func_type_indices {
      continue
    }
    let canonical_type_idx = store.get_func_canonical_type_idx(store_addr)
    let type_idx = if canonical_type_idx >= 0 {
      canonical_type_idx
    } else {
      store.get_func_type_idx(store_addr)
    }
    entries.push((func_ptr, type_idx))
  }
  entries
}

///|
/// Get function name from exports or generate default name "func_N"
pub fn get_func_name(mod_ : @types.Module, func_idx : Int32) -> String {
  for exp in mod_.exports {
    if exp.desc is Func(idx) && idx == func_idx {
      return exp.name
    }
  }
  "func_\{func_idx}"
}

///|
/// Evaluate element segment offset constant expression
/// Supports i32.const, i64.const (for table64), i32.add, i32.sub, i32.mul, global.get for computing offsets
pub fn eval_elem_offset_expr(
  instrs : ArrayView[@types.Instruction],
  globals : Array[@runtime.GlobalInstance],
) -> Int32 raise @runtime.RuntimeError {
  let stack : Array[Int32] = []
  for instr in instrs {
    match instr {
      I32Const(n) => stack.push(n)
      I64Const(n) => stack.push(n.to_int()) // For table64 offset expressions
      GlobalGet(idx) =>
        if idx < globals.length() {
          match globals[idx].get() {
            I32(n) => stack.push(n)
            I64(n) => stack.push(n.to_int()) // For table64
            _ => ()
          }
        }
      I32Add =>
        if stack.length() >= 2 {
          let b = stack.pop()
          let a = stack.pop()
          stack.push(a.unwrap() + b.unwrap())
        }
      I32Sub =>
        if stack.length() >= 2 {
          let b = stack.pop()
          let a = stack.pop()
          stack.push(a.unwrap() - b.unwrap())
        }
      I32Mul =>
        if stack.length() >= 2 {
          let b = stack.pop()
          let a = stack.pop()
          stack.push(a.unwrap() * b.unwrap())
        }
      I64Add =>
        if stack.length() >= 2 {
          let b = stack.pop()
          let a = stack.pop()
          stack.push(a.unwrap() + b.unwrap())
        }
      I64Sub =>
        if stack.length() >= 2 {
          let b = stack.pop()
          let a = stack.pop()
          stack.push(a.unwrap() - b.unwrap())
        }
      I64Mul =>
        if stack.length() >= 2 {
          let b = stack.pop()
          let a = stack.pop()
          stack.push(a.unwrap() * b.unwrap())
        }
      _ => () // Ignore other instructions
    }
  }
  if stack.length() > 0 {
    stack[stack.length() - 1]
  } else {
    0
  }
}

///|
/// Bind the Store's authoritative tables without replaying element initializers.
pub fn bind_instance_tables(
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  jm : @compiled_jit.JITModule,
) -> Unit raise @runtime.RuntimeError {
  store.check_instance(instance)
  let tables = Array::makei(instance.table_addrs.length(), i => {
    store.get_jit_table(instance.table_addrs[i])
  })
  jm.init_shared_tables(tables, []) catch {
    InvalidBinding(message) => raise LinkErrorDetail(message)
    _ => raise OutOfMemory
  }
}

///|
/// Initialize per-context data/elem segments for bulk memory/table and GC segment ops.
///
/// This feeds JIT libcalls used by:
/// - memory.init / data.drop
/// - table.init / table.copy / table.fill / elem.drop
/// - array.new_data / array.init_data / array.new_elem / array.init_elem
///
/// Element segments are stored as (value, type_idx) pairs so call_indirect can
/// type-check after table.init/table.fill.
pub fn init_bulk_segments(
  mod_ : @types.Module,
  jm : @compiled_jit.JITModule,
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
) -> Unit raise @runtime.RuntimeError {
  store.check_instance(instance)
  jm.prepare_continuations(mod_.types, store.native_execution) catch {
    JITResourceLimit(kind) => raise ResourceLimitExceeded(kind)
    error =>
      raise LinkErrorDetail("native continuation preparation failed: \{error}")
  }
  // Initial dropped flags from the instantiated instance state.
  let data_dropped : Array[Bool] = []
  for i in 0..<mod_.datas.length() {
    data_dropped.push(
      i >= 0 && i < instance.data_segments.length() && instance.data_dropped(i),
    )
  }
  let elem_dropped : Array[Bool] = []
  for i, elem in mod_.elems {
    let dropped = i >= 0 &&
      i < instance.elem_segments.length() &&
      instance.element_dropped(i)
    // Declarative segments behave as dropped for table.init/array.new_elem.
    let declarative = elem.mode is Declarative
    elem_dropped.push(dropped || declarative)
  }

  // Reuse the values evaluated during instantiation, including object identity.
  let elem_pairs : Array[Array[Int64]] = []
  for index in 0..<instance.elem_segments.length() {
    let values = instance.element_values(index)
    let pairs : Array[Int64] = []
    for value in values {
      // Encode the value to the JIT segment format (value bits + type idx for funcref).
      let mut raw = @wasm_milkir.NULL_REF
      let mut ty = -1L
      match value {
        Null => ()
        I31(n) => raw = @wasmoon_jit.encode_i31(n)
        ExternRef(host_idx) => raw = encode_extern_value(host_idx, store)
        StructRef(idx) =>
          // JIT GC refs are encoded as (gc_ref << 1), where gc_ref = idx + 1.
          raw = (idx + 1).to_int64() << 1
        ArrayRef(idx) => raw = (idx + 1).to_int64() << 1
        FuncRef(store_addr) => {
          raw = encode_store_funcref_for_jit(value, store, jm, instance)
          ty = store.get_func_canonical_type_idx(store_addr).to_int64()
        }
        // Numeric / unsupported values are not valid in element segments.
        _ => ()
      }
      pairs.push(raw)
      pairs.push(ty)
    }
    elem_pairs.push(pairs)
  }
  jm.setup_segments(mod_.datas, elem_pairs, data_dropped~, elem_dropped~) catch {
    _ => raise OutOfMemory
  }
  jm.bind_segment_drop_flags(instance)
}

///|
/// Build borrowed `FuncType` signatures for zero-copy `JITModule` loading.
pub fn build_readonly_func_signatures(
  mod_ : @types.Module,
) -> FixedArray[@types.FuncType] {
  let num_imports = count_func_imports(mod_.imports)
  let total_funcs = num_imports + mod_.funcs.length()
  let empty = @types.FuncType([], [])
  let signatures = FixedArray::make(total_funcs, empty)
  let mut func_import_idx = 0
  for imp in mod_.imports {
    if imp.desc is Func(type_idx) {
      if func_import_idx >= 0 &&
        func_import_idx < total_funcs &&
        type_idx >= 0 &&
        type_idx < mod_.types.length() {
        signatures[func_import_idx] = mod_.validated_func_type_at(type_idx)
      }
      func_import_idx += 1
    }
  }
  for i, type_idx in mod_.funcs {
    let func_idx = num_imports + i
    if type_idx >= 0 && type_idx < mod_.types.length() {
      signatures[func_idx] = mod_.validated_func_type_at(type_idx)
    }
  }
  signatures
}

///|
/// Build borrowed `FuncType` signatures directly from `ValidatedModule`.
pub fn build_validated_readonly_func_signatures(
  validated : @validator.ValidatedModule,
) -> FixedArray[@types.FuncType] {
  let imports = validated.imports()
  let funcs = validated.funcs()
  let types = validated.types()
  let mut num_imports = 0
  for imp in imports {
    if imp.desc is Func(_) {
      num_imports += 1
    }
  }
  let total_funcs = num_imports + funcs.length()
  let empty = @types.FuncType([], [])
  let signatures = FixedArray::make(total_funcs, empty)
  let mut func_import_idx = 0
  for imp in imports {
    if imp.desc is Func(type_idx) {
      if func_import_idx < total_funcs &&
        type_idx >= 0 &&
        type_idx < types.length() {
        signatures[func_import_idx] = validated.validated_func_type_at(type_idx)
      }
      func_import_idx += 1
    }
  }
  for i, type_idx in funcs {
    let func_idx = num_imports + i
    if type_idx >= 0 && type_idx < types.length() {
      signatures[func_idx] = validated.validated_func_type_at(type_idx)
    }
  }
  signatures
}

///|
/// Build func_signatures array for JIT module loading
/// Returns Array[(param_types, result_types)] for each function
pub fn build_func_signatures(
  mod_ : @types.Module,
) -> Array[(Array[@types.ValueType], Array[@types.ValueType])] {
  let num_imports = count_func_imports(mod_.imports)
  let total_funcs = num_imports + mod_.funcs.length()
  let signatures : Array[(Array[@types.ValueType], Array[@types.ValueType])] = Array(
    capacity=total_funcs,
  )
  fn append_signature(type_idx : Int32) -> Unit {
    if type_idx < mod_.types.length() {
      let ft = mod_.validated_func_type_at(type_idx)
      signatures.push((ft.params[:].to_owned(), ft.results[:].to_owned()))
    } else {
      signatures.push(([], []))
    }
  }
  // Only function imports consume indices before the local functions.
  for imp in mod_.imports {
    if imp.desc is Func(type_idx) {
      if type_idx < 0 {
        signatures.push(([], []))
      } else {
        append_signature(type_idx)
      }
    }
  }
  for type_idx in mod_.funcs {
    append_signature(type_idx)
  }
  signatures
}

///|
pub using @types {count_func_imports}

// ============================================================
// JIT Hostcall Bridge (Host Closures With Caller)
// ============================================================

///|
fn slot_count_for_type(ty : @types.ValueType) -> Int32 {
  match ty {
    V128 => 2
    _ => 1
  }
}

///|
fn sum_slot_count(types : ArrayView[@types.ValueType]) -> Int32 {
  let mut n = 0
  for ty in types {
    n = n + slot_count_for_type(ty)
  }
  n
}

///|
fn low_u32_bits(raw : Int64) -> Int32 {
  (raw & 0xFFFFFFFFL).to_int()
}

///|
fn lookup_funcref_ptr_for_store_addr(
  store : @runtime.Store,
  store_addr : Int32,
  jit_module : @compiled_jit.JITModule,
  instance : @runtime.ModuleInstance,
) -> Int64? {
  match store_addr_to_module_func_idx(store_addr, instance) {
    Some(func_idx) => {
      let ptr = jit_module.get_func_ptr(func_idx)
      if ptr != 0L {
        return Some(ptr)
      }
    }
    None => ()
  }
  registered_funcref_ptr(store, store_addr)
}

///|
fn lookup_store_addr_for_funcref_ptr(
  store : @runtime.Store,
  func_ptr : Int64,
  jit_module : @compiled_jit.JITModule,
  instance : @runtime.ModuleInstance,
) -> Int32? {
  match registered_funcref_store_addr(store, func_ptr) {
    Some(addr) => return Some(addr)
    None => ()
  }
  match jit_module.find_func_by_pc(func_ptr) {
    Some((func_idx, _, _)) =>
      if func_idx >= 0 && func_idx < instance.func_addrs.length() {
        let addr = instance.func_addrs[func_idx]
        return Some(addr)
      }
    None => ()
  }
  let func_count = jit_module.get_func_count()
  for func_idx in 0..<func_count {
    if func_idx >= 0 &&
      func_idx < instance.func_addrs.length() &&
      jit_module.get_func_ptr(func_idx) == func_ptr {
      let addr = instance.func_addrs[func_idx]
      return Some(addr)
    }
  }
  None
}

///|
fn decode_funcref_to_store_addr(
  raw : Int64,
  store : @runtime.Store,
  jit_module : @compiled_jit.JITModule,
  instance : @runtime.ModuleInstance,
) -> @types.Value {
  if raw == NULL_REF {
    return Null
  }
  if @wasmoon_jit.decode_store_funcref(raw) is Some(address) {
    return FuncRef(address)
  }
  match @wasmoon_jit.decode_funcref_idx(raw) {
    Some(mod_func_idx) =>
      if mod_func_idx >= 0 && mod_func_idx < instance.func_addrs.length() {
        FuncRef(instance.func_addrs[mod_func_idx])
      } else {
        Null
      }
    None =>
      if @wasmoon_jit.is_funcref_ptr(raw) {
        let ptr = @wasmoon_jit.untag_funcref_ptr(raw)
        match
          lookup_store_addr_for_funcref_ptr(store, ptr, jit_module, instance) {
          Some(addr) => FuncRef(addr)
          None => Null
        }
      } else {
        // Fallback: treat as a store address (best-effort).
        FuncRef(raw.to_int())
      }
  }
}

///|
fn encode_store_funcref_for_jit(
  value : @types.Value,
  store : @runtime.Store,
  jit_module : @compiled_jit.JITModule,
  instance : @runtime.ModuleInstance,
) -> Int64 {
  match value {
    Null => NULL_REF
    FuncRef(store_addr) => {
      store.ensure_native_funcref_registered(store_addr)
      if jit_module.has_callable_metadata() {
        @wasmoon_jit.encode_store_funcref(store_addr)
      } else {
        match
          lookup_funcref_ptr_for_store_addr(
            store, store_addr, jit_module, instance,
          ) {
          Some(ptr) => @wasmoon_jit.tag_funcref_ptr(ptr)
          None =>
            match store_addr_to_module_func_idx(store_addr, instance) {
              Some(index) => @wasmoon_jit.encode_funcref_idx(index)
              None => NULL_REF
            }
        }
      }
    }
    _ => NULL_REF
  }
}

///|
fn encode_exception_value_for_jit(
  value : @types.Value,
  store : @runtime.Store,
  jit_module : @compiled_jit.JITModule,
  instance : @runtime.ModuleInstance,
) -> Array[Int64]? raise @runtime.RuntimeError {
  match value {
    ContRef(_) => Some([@wasmoon_jit.value_to_i64(value)])
    I32(n) => Some([@types.ToInt64::to_int64_bits(n)])
    I64(n) => Some([@types.ToInt64::to_int64_bits(n)])
    F32(n) => Some([@types.ToInt64::to_int64_bits(n)])
    F64(n) => Some([@types.ToInt64::to_int64_bits(n)])
    Null => Some([NULL_REF])
    FuncRef(_) =>
      Some([encode_store_funcref_for_jit(value, store, jit_module, instance)])
    ExternRef(idx) => Some([encode_extern_value(idx, store)])
    StructRef(idx) | ArrayRef(idx) => Some([encode_store_heap_ref(store, idx)])
    I31(n) => Some([@wasmoon_jit.encode_i31(n)])
    ExnRef(idx) => Some([store.encode_native_exception(idx)])
    V128(bytes) =>
      if bytes.length() == 16 {
        Some([
          @types.bytes_to_int64_le(bytes, 0),
          @types.bytes_to_int64_le(bytes, 8),
        ])
      } else {
        None
      }
  }
}

///|
fn decode_ref_value(
  ty : @types.ValueType,
  raw : Int64,
  store : @runtime.Store,
  jit_module : @compiled_jit.JITModule,
  instance : @runtime.ModuleInstance,
) -> @types.Value raise @runtime.RuntimeError {
  match ty {
    ContRef
    | RefCont
    | RefContTyped(_)
    | RefNullContTyped(_)
    | NullContRef
    | RefNoCont => @wasmoon_jit.i64_to_value(raw, ty)
    FuncRef | RefFunc | RefFuncTyped(_) | RefNullFuncTyped(_) | NullFuncRef =>
      decode_funcref_to_store_addr(raw, store, jit_module, instance)
    ExternRef | RefExtern | NullExternRef => decode_extern_value(raw, store)
    ExnRef | NullExnRef =>
      if raw == NULL_REF {
        Null
      } else {
        store.decode_native_exception(raw)
      }
    StructRef | RefStruct(_) | RefNullStruct(_) | RefStructAbs =>
      if raw == NULL_REF {
        Null
      } else {
        StructRef(@wasmoon_jit.decode_heap_ref(raw))
      }
    ArrayRef | RefArray(_) | RefNullArray(_) | RefArrayAbs =>
      if raw == NULL_REF {
        Null
      } else {
        ArrayRef(@wasmoon_jit.decode_heap_ref(raw))
      }
    AnyRef | NullRef | RefAny | RefEq | RefNullEq => decode_gc_value(raw, store)
    RefI31 | RefNullI31 =>
      if raw == NULL_REF {
        Null
      } else if (raw & 1L) == 1L {
        I31((raw >> 1).to_int())
      } else {
        Null
      }
    RefNone => Null

    // Non-ref types should not reach here.
    _ => Null
  }
}

///|
fn decode_value(
  frame : @wasmoon_jit.HostcallFrame,
  ty : @types.ValueType,
  slot_idx : Int32,
  store : @runtime.Store,
  jit_module : @compiled_jit.JITModule,
  instance : @runtime.ModuleInstance,
) -> (@types.Value, Int32) raise @runtime.RuntimeError {
  match ty {
    I32 => (I32(low_u32_bits(frame.argument(slot_idx))), 1)
    I64 => (I64(frame.argument(slot_idx)), 1)
    F32 => {
      let bits = low_u32_bits(frame.argument(slot_idx))
      (F32(Float::reinterpret_from_int(bits)), 1)
    }
    F64 => {
      let raw = frame.argument(slot_idx)
      (F64(raw.reinterpret_as_double()), 1)
    }
    V128 => {
      let lo = frame.argument(slot_idx)
      let hi = frame.argument(slot_idx + 1)
      (V128(@types.int64_pair_to_v128_le(lo, hi)), 2)
    }
    _ =>
      (
        decode_ref_value(
          ty,
          frame.argument(slot_idx),
          store,
          jit_module,
          instance,
        ),
        1,
      )
  }
}

///|
fn encode_value(
  ty : @types.ValueType,
  value : @types.Value,
  store : @runtime.Store,
  jit_module : @compiled_jit.JITModule,
  instance : @runtime.ModuleInstance,
) -> Array[Int64]? raise @runtime.RuntimeError {
  match ty {
    ContRef
    | RefCont
    | RefContTyped(_)
    | RefNullContTyped(_)
    | NullContRef
    | RefNoCont =>
      match value {
        Null | ContRef(_) => Some([@wasmoon_jit.value_to_i64(value)])
        _ => None
      }
    I32 =>
      match value {
        I32(n) => Some([n.to_int64() & 0xFFFFFFFFL])
        _ => None
      }
    I64 =>
      match value {
        I64(n) => Some([n])
        _ => None
      }
    F32 =>
      match value {
        F32(f) => Some([f.reinterpret_as_int().to_int64() & 0xFFFFFFFFL])
        _ => None
      }
    F64 =>
      match value {
        F64(d) => Some([d.reinterpret_as_int64()])
        _ => None
      }
    V128 =>
      match value {
        V128(bytes) =>
          if bytes.length() >= 16 {
            let lo = @types.bytes_to_int64_le(bytes, 0)
            let hi = @types.bytes_to_int64_le(bytes, 8)
            Some([lo, hi])
          } else {
            None
          }
        _ => None
      }
    // References.
    FuncRef | RefFunc | RefFuncTyped(_) | RefNullFuncTyped(_) | NullFuncRef =>
      Some([encode_store_funcref_for_jit(value, store, jit_module, instance)])
    ExternRef | RefExtern | NullExternRef =>
      match value {
        Null => Some([NULL_REF])
        ExternRef(idx) => Some([encode_extern_value(idx, store)])
        _ => None
      }
    ExnRef | NullExnRef =>
      match value {
        Null => Some([NULL_REF])
        ExnRef(idx) => Some([store.encode_native_exception(idx)])
        _ => None
      }
    StructRef | RefStruct(_) | RefNullStruct(_) | RefStructAbs =>
      match value {
        Null => Some([NULL_REF])
        StructRef(idx) => Some([encode_store_heap_ref(store, idx)])
        _ => None
      }
    ArrayRef | RefArray(_) | RefNullArray(_) | RefArrayAbs =>
      match value {
        Null => Some([NULL_REF])
        ArrayRef(idx) => Some([encode_store_heap_ref(store, idx)])
        _ => None
      }
    AnyRef | NullRef | RefAny | RefEq | RefNullEq =>
      match value {
        ExternRef(idx) => Some([encode_extern_value(idx, store)])
        Null => Some([NULL_REF])
        I31(n) => Some([@wasmoon_jit.encode_i31(n)])
        StructRef(idx) | ArrayRef(idx) =>
          Some([encode_store_heap_ref(store, idx)])
        _ => None
      }
    RefI31 | RefNullI31 =>
      match value {
        Null => Some([NULL_REF])
        I31(n) => Some([@wasmoon_jit.encode_i31(n)])
        _ => None
      }
    RefNone => Some([NULL_REF])
  }
}

///|
fn runtime_error_to_trap_code(err : @runtime.RuntimeError) -> Int32 {
  match err {
    OutOfBoundsMemoryAccess => 1
    OutOfBoundsTableAccess => 13
    NullReference => 14
    UnalignedAtomic => 15
    CastFailure => 16
    OutOfBoundsArrayAccess => 17
    UninitializedElement => 18
    UndefinedElement => 19
    CallStackExhausted => 2
    Unreachable => 3
    UncaughtException => 12
    IndirectCallTypeMismatch => 4
    InvalidConversion => 5
    DivisionByZero => 6
    IntegerOverflow => 7
    TableAllocationOverflow | TableAllocationFailed => 22
    OutOfMemory => 9
    AllocationTooLarge => 20
    AtomicWaitNonSharedMemory => 21
    _ => 99
  }
}

///|
pub fn jit_import_resolver(
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
) -> (@wasmoon_jit.ImportIdentity) -> @wasmoon_jit.ImportFunctionResolution {
  fn(import_) {
    instance_import_binding(instance, store, import_.function_index)
  }
}

///|
fn instance_import_binding(
  instance : @runtime.ModuleInstance,
  store : @runtime.Store,
  index : Int32,
) -> @wasmoon_jit.ImportFunctionResolution {
  guard index >= 0 && index < instance.func_addrs.length() else {
    return UnsupportedImportFunction
  }
  let address = instance.func_addrs[index]
  if address < 0 {
    return UnsupportedImportFunction
  }
  match store.get_func_inst_opt(address) {
    None => UnsupportedImportFunction
    Some(WasmFunc(_)) if store.lookup_jit_funcref_ptr(address) is Some(pointer) =>
      DirectImportFunction(pointer)
    Some(_) => HostImportFunctionAddr(address)
  }
}

///|
priv enum ImportedCallOutcome {
  ImportedReturned(Array[@types.Value])
  ImportedThrown(Int32, Array[@types.Value])
  ImportedThrownOwned(Int32, Array[@types.Value], @runtime.GcRootLease)
  ImportedPending
  ImportedHostFailed(@runtime.RuntimeError)
}

///|
/// Install a JIT hostcall dispatcher closure on this module context.
///
/// This enables arbitrary imported host functions (stored in `store`) to be
/// called from JIT-compiled wasm via `wasmoon_jit_hostcall`.
pub fn JITModuleContext::install_hostcall_dispatcher(
  self : JITModuleContext,
  store : @runtime.Store,
  instance : @runtime.ModuleInstance,
  before_dispatch~ : () -> Unit raise @runtime.RuntimeError = fn() { () },
  after_dispatch~ : () -> Unit raise @runtime.RuntimeError = fn() { () },
  classify_suspension~ : (@runtime.RuntimeError) -> Bool = fn(_error) { false },
) -> Unit raise @runtime.RuntimeError {
  self.bind_instance(store, instance)
  let jit_module = self.jit_module
  fn call_func_by_addr(
    store : @runtime.Store,
    caller_instance : @runtime.ModuleInstance,
    func_addr : Int32,
    args : Array[@types.Value],
  ) -> ImportedCallOutcome raise @runtime.RuntimeError {
    let inst = store.get_func_inst(func_addr)
    match inst {
      HostFunc(_) | ThrowingHostFunc(_) => {
        let caller = @runtime.Caller(store, caller_instance)
        match inst.invoke_sync_host(caller, args) {
          HostCallReturned(values) => ImportedReturned(values)
          HostCallThrown(tag, values, roots) =>
            ImportedThrownOwned(tag, values, roots)
          HostCallFailed(error) => ImportedHostFailed(error)
        }
      }
      AsyncHostFunc(f) => {
        guard store.native_execution.current_invocation() is Some(invocation_id) else {
          raise AsyncHostRequiresAsyncCall
        }
        guard self.async_host_drivers.get(invocation_id) is Some(driver) else {
          let error = @runtime.RuntimeError::AsyncHostRequiresAsyncCall
          store.record_native_error(invocation_id, error)
          raise error
        }
        let caller = @runtime.Caller(store, caller_instance)
        let polled = driver.poll(func_addr, f, caller, args)
        match polled {
          AsyncHostThrown(tag, values) => ImportedThrown(tag, values)
          AsyncHostReady(values) => ImportedReturned(values)
          AsyncHostPending => ImportedPending
        }
      }
      WasmFunc(_) => {
        let owner = match store.get_func_owner(func_addr) {
          Some(owner_instance) => owner_instance
          None => raise UndefinedElement
        }
        guard owner.func_addrs.search(func_addr) is Some(func_idx) else {
          raise UndefinedElement
        }
        match store.native_execution.current_invocation() {
          Some(invocation_id) =>
            match self.async_host_drivers.get(invocation_id) {
              Some(driver) => {
                let outcome = match
                  self.imported_wasm_continuations.get(invocation_id) {
                  Some(pending) => {
                    if pending.func_addr != func_addr {
                      raise AsyncHostCallInProgress
                    }
                    self.imported_wasm_continuations.remove(invocation_id)
                    pending.continuation.continue_execution_with_exception()
                  }
                  None =>
                    @executor.call_func_by_index_resumable_async_with_exception(
                      store, owner, func_idx, args, driver,
                    )
                }
                match outcome {
                  ResumableReturned(values) => ImportedReturned(values)
                  ResumableThrown(tag_addr, values) =>
                    ImportedThrown(tag_addr, values)
                  ResumableSuspended(continuation) => {
                    self.imported_wasm_continuations.set(invocation_id, {
                      func_addr,
                      continuation,
                    })
                    ImportedPending
                  }
                  ResumableHostFailed(error) => {
                    store.record_native_error(invocation_id, error)
                    raise error
                  }
                }
              }
              None =>
                match
                  @executor.call_func_by_index_with_exception(
                    store, owner, func_idx, args,
                  ) {
                  Returned(values) => ImportedReturned(values)
                  Thrown(tag_addr, values) => ImportedThrown(tag_addr, values)
                  HostFailed(error) => ImportedHostFailed(error)
                }
            }
          None =>
            match
              @executor.call_func_by_index_with_exception(
                store, owner, func_idx, args,
              ) {
              Returned(values) => ImportedReturned(values)
              Thrown(tag_addr, values) => ImportedThrown(tag_addr, values)
              HostFailed(error) => ImportedHostFailed(error)
            }
        }
      }
    }
  }

  fn dispatch(
    frame : @wasmoon_jit.HostcallFrame,
  ) -> @wasmoon_jit.NativeHostcallOutcome {
    try {
      let func_addr = frame.function
      let arg_slots = frame.arguments
      let res_slots = frame.results
      let ft = match store.get_func_type_opt(func_addr) {
        Some(t) => t
        None => return HostcallTrap(3)
      }
      if sum_slot_count(ft.params) != arg_slots ||
        sum_slot_count(ft.results) != res_slots {
        return HostcallTrap(3)
      }

      // Decode args.
      let args : Array[@types.Value] = []
      let mut slot = 0
      for ty in ft.params {
        let (v, used) = decode_value(
          frame, ty, slot, store, jit_module, instance,
        )
        args.push(v)
        slot = slot + used
      }

      // Callers may install additional host-dispatch hooks. Core globals and
      // tables already share their authoritative native storage.
      before_dispatch()
      let invoke_result = call_func_by_addr(store, instance, func_addr, args) catch {
        e => {
          after_dispatch()
          if store.get_func_inst_opt(func_addr) is Some(AsyncHostFunc(_)) ||
            e is AsyncHostRequiresAsyncCall {
            if store.native_execution.current_invocation()
              is Some(invocation_id) {
              store.record_native_error(invocation_id, e)
            }
          }
          if classify_suspension(e) {
            return HostcallSuspended
          }
          return host_error_outcome(e)
        }
      }
      defer (if invoke_result is ImportedThrownOwned(_, _, roots) {
        roots.release()
      })
      // Completion hooks can collect or reenter before these values are encoded.
      let returned_roots = if invoke_result is ImportedReturned(values) {
        let roots = values.filter(value => {
          match value {
            StructRef(_)
            | ArrayRef(_)
            | ExnRef(_)
            | ContRef(_)
            | ExternRef(_) => true
            I32(_)
            | I64(_)
            | F32(_)
            | F64(_)
            | V128(_)
            | FuncRef(_)
            | I31(_)
            | Null => false
          }
        })
        if roots.is_empty() {
          None
        } else {
          Some(store.pin_gc_roots(roots))
        }
      } else {
        None
      }
      defer (if returned_roots is Some(roots) { roots.release() })
      after_dispatch()
      let results : Array[@types.Value] = match invoke_result {
        ImportedReturned(values) => values
        ImportedPending => return HostcallSuspended
        ImportedHostFailed(error) => {
          if classify_suspension(error) {
            return HostcallSuspended
          }
          if store.native_execution.current_invocation() is Some(id) {
            store.record_native_error(id, error)
          }
          return host_error_outcome(error)
        }
        ImportedThrown(tag_addr, values)
        | ImportedThrownOwned(tag_addr, values, _) => {
          // Return through MoonBit cleanup before native guest exception delivery.
          let encoded_values : Array[Int64] = []
          for v in values {
            match
              encode_exception_value_for_jit(v, store, jit_module, instance) {
              Some(words) => encoded_values.append(words)
              None => return HostcallTrap(8)
            }
          }
          jit_module.throw_store_exception_values(tag_addr, encoded_values) catch {
            ExceptionPayloadAllocationFailed => return HostcallTrap(9)
            _ => return HostcallTrap(8)
          }
          return HostcallTrap(8)
        }
      }
      let callee_type_instance = store
        .get_func_owner(func_addr)
        .unwrap_or(instance)
      @executor.validate_call_results(
        store,
        callee_type_instance,
        ft.results,
        results,
      ) catch {
        error => {
          if store.native_execution.current_invocation() is Some(id) {
            store.record_native_error(id, error)
          }
          return host_error_outcome(error)
        }
      }

      // Encode results right after the arg slots region.
      let mut out_slot = 0
      for i, ty in ft.results {
        let slots = encode_value(ty, results[i], store, jit_module, instance)
        match slots {
          None => return HostcallTrap(3)
          Some(encoded_slots) => {
            for j in 0..<encoded_slots.length() {
              frame.set_result(out_slot + j, encoded_slots[j])
            }
            out_slot = out_slot + encoded_slots.length()
          }
        }
      }
      HostcallCompleted
    } catch {
      error => host_error_outcome(error)
    }
  }
  jit_module.set_hostcall_frame_callback(dispatch, on_nova_error=fn(error) {
    if store.native_execution.current_invocation() is Some(id) {
      store.record_native_error(id, error)
      true
    } else {
      false
    }
  })
}

///|
fn host_error_outcome(
  error : @runtime.RuntimeError,
) -> @wasmoon_jit.NativeHostcallOutcome {
  match error {
    HostExit(code) => HostcallExit(code)
    _ => HostcallTrap(runtime_error_to_trap_code(error))
  }
}
