///|
priv struct LazyValidatedBodies {
  validation_ctx : ValidationContext
  decode_body : (Int32) -> @types.FunctionCode?
  decoded_codes : FixedArray[@types.FunctionCode?]
  mut all_codes_materialized : Bool
  lookup_name : ((Int32) -> String?)?
  decode_all_names : (() -> Map[Int32, String])?
  mut names_materialized : Bool
}

///|
/// Protected validation evidence over an independently owned module snapshot.
/// Accessors return editable section copies, never the accepted backing arrays.
struct ValidatedModule {
  module_ : @types.Module
  features : WasmFeatures
  types_view : ReadOnlyArray[@types.SubType]
  type_rec_groups_view : ReadOnlyArray[Int32]
  canonical_type_indices_view : ReadOnlyArray[Int32]
  imports_view : ReadOnlyArray[@types.Import]
  funcs_view : ReadOnlyArray[Int32]
  tables_view : ReadOnlyArray[@types.Table]
  memories_view : ReadOnlyArray[@types.MemoryType]
  globals_view : ReadOnlyArray[@types.Global]
  exports_view : ReadOnlyArray[@types.Export]
  elems_view : ReadOnlyArray[@types.Element]
  datas_view : ReadOnlyArray[@types.Data]
  tags_view : ReadOnlyArray[@types.TagType]
  callable_mask_view : ReadOnlyArray[Bool]
  export_func_names : Map[Int32, String]
  mut uses_continuation_gc_storage : Bool
  lazy_bodies : LazyValidatedBodies?
}

///|
fn build_export_function_names(
  exports : Array[@types.Export],
) -> Map[Int32, String] {
  let names : Map[Int32, String] = Map([])
  for exp in exports {
    if exp.desc is Func(idx) && !exp.name.is_empty() && !names.contains(idx) {
      names[idx] = exp.name
    }
  }
  names
}

///|
fn detect_continuation_gc_storage(module_ : @types.Module) -> Bool {
  let mut has_cont_storage_type = false
  for subtype in module_.types {
    match subtype.composite {
      Struct(struct_) =>
        for field in struct_.fields {
          if field.storage_type is Val(ty) && ty.is_continuation_ref() {
            has_cont_storage_type = true
            break
          }
        }
      Array(array) =>
        if array.element.storage_type is Val(ty) && ty.is_continuation_ref() {
          has_cont_storage_type = true
        }
      Func(_) | Cont(_) => ()
    }
    if has_cont_storage_type {
      break
    }
  }
  if !has_cont_storage_type {
    return false
  }
  fn type_has_cont(index : Int32) -> Bool {
    guard module_.types.get(index) is Some(subtype) else { return false }
    match subtype.composite {
      Struct(struct_) =>
        struct_.fields.any(field => {
          field.storage_type is Val(ty) && ty.is_continuation_ref()
        })
      Array(array) =>
        array.element.storage_type is Val(ty) && ty.is_continuation_ref()
      Func(_) | Cont(_) => false
    }
  }
  fn body_uses_cont(body : ReadOnlyArray[@types.Instruction]) -> Bool {
    let pending = [body]
    while pending.pop() is Some(instructions) {
      for instruction in instructions {
        match instruction {
          Block(_, inner) | Loop(_, inner) | TryTable(_, _, inner) =>
            pending.push(inner)
          If(_, yes, no) => {
            pending.push(no)
            pending.push(yes)
          }
          StructNew(index)
          | StructNewDefault(index)
          | StructGet(index, _)
          | StructGetS(index, _)
          | StructGetU(index, _)
          | StructSet(index, _)
          | ArrayNew(index)
          | ArrayNewDefault(index)
          | ArrayNewFixed(index, _)
          | ArrayNewData(index, _)
          | ArrayNewElem(index, _)
          | ArrayGet(index)
          | ArrayGetS(index)
          | ArrayGetU(index)
          | ArraySet(index)
          | ArrayFill(index)
          | ArrayInitData(index, _)
          | ArrayInitElem(index, _) => if type_has_cont(index) { return true }
          ArrayCopy(destination, source) =>
            if type_has_cont(destination) || type_has_cont(source) {
              return true
            }
          _ => ()
        }
      }
    }
    false
  }
  for code in module_.codes {
    if body_uses_cont(code.body) {
      return true
    }
  }
  for global in module_.globals {
    if body_uses_cont(global.init) {
      return true
    }
  }
  for table in module_.tables {
    if table.init is Some(init) && body_uses_cont(init) {
      return true
    }
  }
  for element in module_.elems {
    for init in element.init {
      if body_uses_cont(init) {
        return true
      }
    }
  }
  false
}

///|
fn build_callable_function_mask(module_ : @types.Module) -> ReadOnlyArray[Bool] {
  let num_imports = @types.count_func_imports(module_.imports)
  let total_funcs = num_imports + module_.funcs.length()
  let mask = Array::make(total_funcs, false)
  for i in 0..<num_imports {
    mask[i] = true
  }
  fn mark_expr(expr : ReadOnlyArray[@types.Instruction]) -> Unit {
    for instr in expr {
      if instr is RefFunc(func_idx) && func_idx >= 0 && func_idx < total_funcs {
        mask[func_idx] = true
      }
    }
  }
  for elem in module_.elems {
    for init in elem.init {
      mark_expr(init)
    }
  }
  for global in module_.globals {
    mark_expr(global.init)
  }
  for table in module_.tables {
    if table.init is Some(init) {
      mark_expr(init)
    }
  }
  for exp in module_.exports {
    if exp.desc is Func(func_idx) && func_idx >= 0 && func_idx < total_funcs {
      mask[func_idx] = true
    }
  }
  if module_.start is Some(start_idx) &&
    start_idx >= 0 &&
    start_idx < total_funcs {
    mask[start_idx] = true
  }
  ReadOnlyArray::from_array(mask)
}

///|
fn make_validated_module(
  module_ : @types.Module,
  features : WasmFeatures,
  canonical? : ReadOnlyArray[Int32],
  lazy_bodies~ : LazyValidatedBodies? = None,
) -> ValidatedModule {
  let canonical_type_indices_view = match canonical {
    Some(c) => c
    None =>
      ReadOnlyArray::from_array(
        @types.compute_canonical_type_indices(
          module_.types,
          type_rec_groups=module_.type_rec_groups,
        ),
      )
  }
  let validated : ValidatedModule = {
    module_,
    features,
    types_view: ReadOnlyArray::from_array(module_.types),
    type_rec_groups_view: ReadOnlyArray::from_array(module_.type_rec_groups),
    canonical_type_indices_view,
    imports_view: ReadOnlyArray::from_array(module_.imports),
    funcs_view: ReadOnlyArray::from_array(module_.funcs),
    tables_view: ReadOnlyArray::from_array(module_.tables),
    memories_view: ReadOnlyArray::from_array(module_.memories),
    globals_view: ReadOnlyArray::from_array(module_.globals),
    exports_view: ReadOnlyArray::from_array(module_.exports),
    elems_view: ReadOnlyArray::from_array(module_.elems),
    datas_view: ReadOnlyArray::from_array(module_.datas),
    tags_view: ReadOnlyArray::from_array(module_.tags),
    callable_mask_view: build_callable_function_mask(module_),
    export_func_names: build_export_function_names(module_.exports),
    uses_continuation_gc_storage: false,
    lazy_bodies,
  }
  if lazy_bodies is Some(_) {
    // Only materialize lazy bodies eagerly when a GC struct/array declares a
    // continuation-ref field; otherwise detect_continuation_gc_storage is O(types).
    let mut has_cont_storage_type = false
    for subtype in module_.types {
      match subtype.composite {
        Struct(struct_) =>
          for field in struct_.fields {
            if field.storage_type is Val(ty) && ty.is_continuation_ref() {
              has_cont_storage_type = true
              break
            }
          }
        Array(array) =>
          if array.element.storage_type is Val(ty) && ty.is_continuation_ref() {
            has_cont_storage_type = true
          }
        Func(_) | Cont(_) => ()
      }
      if has_cont_storage_type {
        break
      }
    }
    if has_cont_storage_type {
      validated.materialize_all_codes()
      validated.uses_continuation_gc_storage = detect_continuation_gc_storage(
        validated.module_,
      )
    }
  } else {
    validated.uses_continuation_gc_storage = detect_continuation_gc_storage(
      module_,
    )
  }
  validated
}

///|
/// The policy used to validate this snapshot.
pub fn ValidatedModule::features(self : ValidatedModule) -> WasmFeatures {
  self.features
}

///|
/// A closed set of Core modules with no host-provided GC objects can only
/// construct managed objects if one of them declares a struct or array type.
pub fn ValidatedModule::declares_gc_objects(self : ValidatedModule) -> Bool {
  self.module_.types.any(t => t.composite is (Struct(_) | Array(_)))
}

///|
pub fn ValidatedModule::new(
  module_ : @types.Module,
  bulk_memory~ : Bool = true,
  stack_switching~ : Bool = false,
  features~ : WasmFeatures = WasmFeatures(bulk_memory~, stack_switching~),
) -> ValidatedModule raise ValidationError {
  let module_ = module_.snapshot()
  validate_module(module_, features~)
  make_validated_module(module_, features)
}

///|
/// Validate an independently owned snapshot with function/instruction context
/// diagnostics attached to any raised `ValidationError::WithContext`.
pub fn ValidatedModule::new_with_context(
  module_ : @types.Module,
  bulk_memory~ : Bool = true,
  stack_switching~ : Bool = false,
  features~ : WasmFeatures = WasmFeatures(bulk_memory~, stack_switching~),
) -> ValidatedModule raise ValidationError {
  let module_ = module_.snapshot()
  validate_module_with_context(module_, features~)
  make_validated_module(module_, features)
}

///|
/// Validate module declarations without decoding Section-10 function bodies.
pub fn validate_module_declarations_only(
  declarations : @types.Module,
  features~ : WasmFeatures = WasmFeatures(),
) -> Unit raise ValidationError {
  validate_declarations_and_context(declarations, features) |> ignore
}

///|
/// Construct `ValidatedModule` from declaration sections paired with a verified
/// cache hit whose digest already attests full binary + feature validation.
/// Any body subsequently requested through `function()` or `snapshot()` is
/// decoded and validated on demand before escaping.
pub fn ValidatedModule::from_trusted_cache_declarations(
  declarations : @types.Module,
  decode_body : (Int32) -> @types.FunctionCode?,
  lookup_name~ : ((Int32) -> String?)? = None,
  decode_all_names~ : (() -> Map[Int32, String])? = None,
  features~ : WasmFeatures = WasmFeatures(),
) -> ValidatedModule raise ValidationError {
  let module_ = { ..declarations.snapshot(), codes: [], func_names: Map([]), }
  let validation_ctx = validate_declarations_and_context(module_, features)
  let count = module_.funcs.length()
  let lazy_bodies : LazyValidatedBodies = {
    validation_ctx,
    decode_body,
    decoded_codes: FixedArray::make(count, None),
    all_codes_materialized: count == 0,
    lookup_name,
    decode_all_names,
    names_materialized: lookup_name is None && decode_all_names is None,
  }
  make_validated_module(module_, features, lazy_bodies=Some(lazy_bodies))
}

///|
fn ValidatedModule::materialize_one_code(
  self : ValidatedModule,
  index : Int32,
) -> @types.FunctionCode? {
  let count = self.funcs_view.length()
  guard index >= 0 && index < count else { return None }
  match self.lazy_bodies {
    None =>
      if index < self.module_.codes.length() {
        Some(self.module_.codes[index])
      } else {
        None
      }
    Some(deferred) => {
      if deferred.decoded_codes[index] is Some(code) {
        return Some(code)
      }
      guard (deferred.decode_body)(index) is Some(code) else { return None }
      let type_idx = self.funcs_view[index]
      let func_type = self.module_.validated_func_type_at(type_idx)
      validate_function(deferred.validation_ctx, func_type, code) catch {
        _ => return None
      }
      deferred.decoded_codes[index] = Some(code)
      Some(code)
    }
  }
}

///|
fn ValidatedModule::materialize_all_codes(self : ValidatedModule) -> Unit {
  guard self.lazy_bodies is Some(deferred) && !deferred.all_codes_materialized else {
    return
  }
  let count = self.funcs_view.length()
  let codes : Array[@types.FunctionCode] = Array(capacity=count)
  for i in 0..<count {
    guard self.materialize_one_code(i) is Some(code) else {
      abort("trusted cache function body \{i} failed lazy validation")
    }
    codes.push(code)
  }
  self.module_.codes.clear()
  self.module_.codes.append(codes)
  deferred.all_codes_materialized = true
}

///|
fn ValidatedModule::materialize_all_names(self : ValidatedModule) -> Unit {
  guard self.lazy_bodies is Some(deferred) && !deferred.names_materialized else {
    return
  }
  if deferred.decode_all_names is Some(decode) {
    for index, name in decode() {
      self.module_.func_names.set(index, name)
    }
  }
  deferred.names_materialized = true
}

///|
pub fn ValidatedModule::snapshot(self : ValidatedModule) -> @types.Module {
  self.materialize_all_codes()
  self.materialize_all_names()
  self.module_.snapshot()
}

///|
/// Copy module-level declarations without duplicating per-function code bodies
/// or debug function-name maps.
pub fn ValidatedModule::declaration_snapshot(
  self : ValidatedModule,
) -> @types.Module {
  {
    ..self.module_,
    types: self.module_.types.copy(),
    type_rec_groups: self.module_.type_rec_groups.copy(),
    imports: self.module_.imports.copy(),
    funcs: [],
    tables: self.module_.tables.copy(),
    memories: self.module_.memories.copy(),
    globals: self.module_.globals.copy(),
    exports: self.module_.exports.copy(),
    elems: self.module_.elems.copy(),
    codes: [],
    datas: self.module_.datas.copy(),
    tags: self.module_.tags.copy(),
    func_names: Map([]),
  }
}

///|
pub fn ValidatedModule::uses_continuation_gc_storage(
  self : ValidatedModule,
) -> Bool {
  self.uses_continuation_gc_storage
}

///|
pub fn ValidatedModule::function(
  self : ValidatedModule,
  index : Int32,
) -> (@types.FunctionCode, Int32, @types.FuncType)? {
  guard index >= 0 && index < self.funcs_view.length() else { return None }
  guard self.materialize_one_code(index) is Some(code) else { return None }
  let type_index = self.funcs_view[index]
  Some((code, type_index, self.module_.validated_func_type_at(type_index)))
}

///|
/// The start index from the accepted snapshot, independent of host callbacks.
pub fn ValidatedModule::start(self : ValidatedModule) -> Int32? {
  self.module_.start
}

///|
pub fn ValidatedModule::local_function_count(self : ValidatedModule) -> Int32 {
  self.funcs_view.length()
}

///|
pub fn ValidatedModule::types(
  self : ValidatedModule,
) -> ReadOnlyArray[@types.SubType] {
  self.types_view
}

///|
pub fn ValidatedModule::type_rec_groups(
  self : ValidatedModule,
) -> ReadOnlyArray[Int32] {
  self.type_rec_groups_view
}

///|
pub fn ValidatedModule::canonical_type_indices(
  self : ValidatedModule,
) -> ReadOnlyArray[Int32] {
  self.canonical_type_indices_view
}

///|
pub fn ValidatedModule::imports(
  self : ValidatedModule,
) -> ReadOnlyArray[@types.Import] {
  self.imports_view
}

///|
pub fn ValidatedModule::funcs(self : ValidatedModule) -> ReadOnlyArray[Int32] {
  self.funcs_view
}

///|
pub fn ValidatedModule::tables(
  self : ValidatedModule,
) -> ReadOnlyArray[@types.Table] {
  self.tables_view
}

///|
pub fn ValidatedModule::memories(
  self : ValidatedModule,
) -> ReadOnlyArray[@types.MemoryType] {
  self.memories_view
}

///|
pub fn ValidatedModule::globals(
  self : ValidatedModule,
) -> ReadOnlyArray[@types.Global] {
  self.globals_view
}

///|
pub fn ValidatedModule::exports(
  self : ValidatedModule,
) -> ReadOnlyArray[@types.Export] {
  self.exports_view
}

///|
pub fn ValidatedModule::elems(
  self : ValidatedModule,
) -> ReadOnlyArray[@types.Element] {
  self.elems_view
}

///|
pub fn ValidatedModule::datas(
  self : ValidatedModule,
) -> ReadOnlyArray[@types.Data] {
  self.datas_view
}

///|
pub fn ValidatedModule::tags(
  self : ValidatedModule,
) -> ReadOnlyArray[@types.TagType] {
  self.tags_view
}

///|
/// Mask over total module function space (`imports + local funcs`) marking
/// functions that may be referenced as callables (imports, exports, start,
/// and `ref.func` declarations).
pub fn ValidatedModule::callable_function_mask(
  self : ValidatedModule,
) -> ReadOnlyArray[Bool] {
  self.callable_mask_view
}

///|
pub fn ValidatedModule::copy_function_names(
  self : ValidatedModule,
) -> Map[Int32, String] {
  self.materialize_all_names()
  if self.module_.func_names.is_empty() {
    Map([])
  } else {
    self.module_.func_names.copy()
  }
}

///|
pub fn ValidatedModule::function_name(
  self : ValidatedModule,
  index : Int32,
) -> String? {
  if self.lazy_bodies is Some(deferred) && !deferred.names_materialized {
    if deferred.lookup_name is Some(lookup) {
      return lookup(index)
    }
  }
  self.module_.func_names.get(index)
}

///|
pub fn ValidatedModule::jit_function_name_opt(
  self : ValidatedModule,
  index : Int32,
) -> String? {
  if self.function_name(index) is Some(name) && !name.is_empty() {
    return Some(name)
  }
  self.export_func_names.get(index)
}

///|
pub fn ValidatedModule::jit_function_name(
  self : ValidatedModule,
  index : Int32,
) -> String {
  self.jit_function_name_opt(index).unwrap_or("func_\{index}")
}

///|
pub fn ValidatedModule::validated_func_type_at(
  self : ValidatedModule,
  idx : Int32,
) -> @types.FuncType {
  self.module_.validated_func_type_at(idx)
}
