///|
priv struct LazyValidatedBodies {
  validation_ctx : ValidationContext
  skeleton : @parser.ModuleSkeleton
  decoded_codes : FixedArray[@types.FunctionCode?]
  decoded_sources : FixedArray[ReadOnlyArray[@types.InstructionSource]?]
  bodies_prevalidated : Bool
  mutated_tables : ReadOnlyArray[Bool]?
  function_effects : @function_effects.FunctionEffectSummary?
  mut all_codes_materialized : Bool
  mut names_materialized : Bool
}

///|
/// Structured error returned when validating a binary `@parser.ModuleSkeleton`.
pub(all) suberror SkeletonValidationError {
  Parse(@parser.ParserError)
  Validate(ValidationError)
}

///|
/// Protected validation evidence over an independently owned module snapshot.
/// Accessors return editable section copies, never the accepted backing arrays.
struct ValidatedModule {
  module_ : @types.Module
  features : WasmFeatures
  required_feature_bits : Int32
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
  mut compilation_summary : (Int64, Int32)?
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
/// Return true when any declared GC struct or array type contains a
/// continuation-reference field or element.
pub fn types_declare_continuation_gc_storage(
  types : ArrayView[@types.SubType],
) -> Bool {
  for subtype in types {
    match subtype.composite {
      Struct(struct_) =>
        for field in struct_.fields {
          if field.storage_type is Val(ty) && ty.is_continuation_ref() {
            return true
          }
        }
      Array(array) =>
        if array.element.storage_type is Val(ty) && ty.is_continuation_ref() {
          return true
        }
      Func(_) | Cont(_) => ()
    }
  }
  false
}

///|
/// Inspect raw module syntax when no validation evidence is available.
pub fn detect_continuation_gc_storage(module_ : @types.Module) -> Bool {
  if !types_declare_continuation_gc_storage(module_.types[:]) {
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
/// Compute `(compilation_units, max_nesting_depth)` matching `ResourceBudget`
/// module admission accounting.
pub fn measure_module_compilation_units(
  module_ : @types.Module,
) -> (Int64, Int32) {
  let mut units = 0L
  let mut max_depth = 0
  fn charge(amount : Int32) -> Unit {
    units += amount.to_int64()
  }
  fn expression(body : ReadOnlyArray[@types.Instruction]) -> Unit {
    let stack : Array[(ReadOnlyArray[@types.Instruction], Int32, Int32)] = [
      (body, 0, 0),
    ]
    while stack.pop() is Some((seq, index, depth)) {
      if index >= seq.length() {
        continue
      }
      charge(1)
      stack.push((seq, index + 1, depth))
      fn child(sub : ReadOnlyArray[@types.Instruction]) -> Unit {
        let next_depth = depth + 1
        if next_depth > max_depth {
          max_depth = next_depth
        }
        stack.push((sub, 0, next_depth))
      }
      match seq[index] {
        Block(_, sub) | Loop(_, sub) => child(sub)
        If(_, yes, no) => {
          child(no)
          child(yes)
        }
        TryTable(_, handlers, sub) => {
          charge(handlers.length())
          child(sub)
        }
        BrTable(labels, _) => charge(labels.length())
        SelectTyped(types) => charge(types.length())
        Resume(_, handlers)
        | ResumeThrow(_, _, handlers)
        | ResumeThrowRef(_, handlers) => charge(handlers.length())
        _ => ()
      }
    }
  }
  charge(module_.types.length())
  charge(module_.type_rec_groups.length())
  charge(module_.imports.length())
  charge(module_.funcs.length())
  charge(module_.tables.length())
  charge(module_.memories.length())
  charge(module_.globals.length())
  charge(module_.exports.length())
  charge(module_.elems.length())
  charge(module_.codes.length())
  charge(module_.datas.length())
  charge(module_.tags.length())
  charge(module_.func_names.length())
  for type_ in module_.types {
    charge(type_.supertypes.length())
    match type_.composite {
      Func(ft) => {
        charge(ft.params.length())
        charge(ft.results.length())
      }
      Struct(st) => charge(st.fields.length())
      Array(_) | Cont(_) => charge(1)
    }
  }
  for import_ in module_.imports {
    charge(import_.mod_name.length())
    charge(import_.name.length())
  }
  for export_ in module_.exports {
    charge(export_.name.length())
  }
  for _, name in module_.func_names {
    charge(name.length())
  }
  for table in module_.tables {
    if table.init is Some(body) {
      expression(body)
    }
  }
  for global in module_.globals {
    expression(global.init)
  }
  for element in module_.elems {
    if element.mode is Active(_, offset) {
      expression(offset)
    }
    charge(element.init.length())
    for body in element.init {
      expression(body)
    }
  }
  for data in module_.datas {
    charge(data.init.length())
    expression(data.offset)
  }
  for code in module_.codes {
    charge(code.locals.length())
    expression(code.body)
  }
  (units, max_depth)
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
  required_feature_bits~ : Int32 = 0,
  canonical? : ReadOnlyArray[Int32],
  compilation_summary~ : (Int64, Int32)? = None,
  uses_continuation_gc_storage_hint~ : Bool? = None,
  lazy_bodies~ : LazyValidatedBodies? = None,
) -> ValidatedModule raise ValidationError {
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
    required_feature_bits,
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
    compilation_summary,
    lazy_bodies,
  }
  match uses_continuation_gc_storage_hint {
    Some(flag) => validated.uses_continuation_gc_storage = flag
    None =>
      if lazy_bodies is Some(_) {
        if types_declare_continuation_gc_storage(module_.types[:]) {
          validated.materialize_all_codes_checked()
          validated.uses_continuation_gc_storage = detect_continuation_gc_storage(
            validated.module_,
          )
        }
      } else {
        validated.uses_continuation_gc_storage = detect_continuation_gc_storage(
          module_,
        )
      }
  }
  validated
}

///|
/// The policy used to validate this snapshot.
pub fn ValidatedModule::features(self : ValidatedModule) -> WasmFeatures {
  self.features
}

///|
/// Section-10 proposal bits required by this module's function bodies.
pub fn ValidatedModule::required_feature_bits(self : ValidatedModule) -> Int32 {
  self.required_feature_bits
}

///|
/// Return or compute `(compilation_units, max_nesting_depth)` for budget admission.
pub fn ValidatedModule::compilation_summary(
  self : ValidatedModule,
) -> (Int64, Int32) raise ValidationError {
  if self.compilation_summary is Some(summary) {
    return summary
  }
  self.materialize_all_codes_checked()
  self.materialize_all_names_checked()
  let summary = measure_module_compilation_units(self.module_)
  self.compilation_summary = Some(summary)
  summary
}

///|
/// Return a precomputed `(compilation_units, max_nesting_depth)` summary when
/// already available without forcing deferred Section-10 decoding.
pub fn ValidatedModule::cached_compilation_summary(
  self : ValidatedModule,
) -> (Int64, Int32)? {
  self.compilation_summary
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
  features~ : WasmFeatures = WasmFeatures(),
) -> ValidatedModule raise ValidationError {
  let module_ = module_.snapshot()
  let required_feature_bits = validate_module_core(
    module_,
    features,
    with_context=false,
  )
  make_validated_module(module_, features, required_feature_bits~)
}

///|
/// Validate an independently owned snapshot with function/instruction context
/// diagnostics attached to any raised `ValidationError::WithContext`.
pub fn ValidatedModule::new_with_context(
  module_ : @types.Module,
  features~ : WasmFeatures = WasmFeatures(),
) -> ValidatedModule raise ValidationError {
  let module_ = module_.snapshot()
  let required_feature_bits = validate_module_core(
    module_,
    features,
    with_context=true,
  )
  make_validated_module(module_, features, required_feature_bits~)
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
/// Trusted-cache capability: construct `ValidatedModule` from a bounded
/// `@parser.ModuleSkeleton` paired with a verified `.cwasm` cache hit whose
/// cryptographic source digest and recorded `required_feature_bits` match the
/// binary and active `WasmFeatures` policy. Any body subsequently accessed
/// through `function()`, `function_checked()`, or `try_snapshot()` still
/// enforces `ParseLimits` and `validate_function` before escaping.
pub fn ValidatedModule::from_trusted_cache_skeleton(
  skeleton : @parser.ModuleSkeleton,
  features~ : WasmFeatures = WasmFeatures(),
  required_feature_bits~ : Int32 = 0,
  compilation_summary~ : (Int64, Int32)? = None,
  uses_continuation_gc_storage~ : Bool? = None,
) -> ValidatedModule raise ValidationError {
  features.check_required_bits(required_feature_bits)
  let module_ = { ..skeleton.declarations(), codes: [], func_names: Map([]), }
  let validation_ctx = validate_declarations_and_context(module_, features)
  let canonical = ReadOnlyArray::from_array(
    validation_ctx.subtyping_ctx.canonical1.to_owned(),
  )
  let count = module_.funcs.length()
  let lazy_bodies : LazyValidatedBodies = {
    validation_ctx,
    skeleton,
    decoded_codes: FixedArray::make(count, None),
    decoded_sources: FixedArray::make(count, None),
    bodies_prevalidated: false,
    mutated_tables: None,
    function_effects: None,
    all_codes_materialized: count == 0,
    names_materialized: false,
  }
  make_validated_module(
    module_,
    features,
    required_feature_bits~,
    canonical~,
    compilation_summary~,
    uses_continuation_gc_storage_hint=uses_continuation_gc_storage,
    lazy_bodies=Some(lazy_bodies),
  )
}

///|
fn measure_declaration_compilation_units(
  module_ : @types.Module,
) -> (Int64, Int32) {
  let decl_only : @types.Module = { ..module_, codes: [], func_names: Map([]), }
  let (base_units, base_depth) = measure_module_compilation_units(decl_only)
  (base_units + module_.funcs.length().to_int64(), base_depth)
}

///|
/// Validate an entire `@parser.ModuleSkeleton` eagerly—including every
/// Section-10 function body via zero-AST streaming validation—while keeping
/// per-function ASTs, `InstructionSource` arrays, and `"name"` entries lazy.
/// Set `collect_function_effects=false` when execution cannot promote functions.
pub fn ValidatedModule::from_skeleton(
  skeleton : @parser.ModuleSkeleton,
  features~ : WasmFeatures = WasmFeatures(),
  with_context~ : Bool = false,
  collect_function_effects~ : Bool = true,
) -> ValidatedModule raise SkeletonValidationError {
  let module_ = { ..skeleton.declarations(), codes: [], func_names: Map([]), }
  let validation_ctx = validate_declarations_and_context(module_, features) catch {
    err => {
      skeleton.validate_function_bodies_syntax() catch {
        parse_err => raise Parse(parse_err)
      }
      raise Validate(decorate_validation_error(err, with_context))
    }
  }
  let count = module_.funcs.length()
  let num_imports = @types.count_func_imports(module_.imports)
  let total_tables = validation_ctx.tables.length()
  let mutated_tables = FixedArray::make(total_tables, false)
  let effects = Ref(
    if collect_function_effects {
      @function_effects.FunctionEffectCollector::new(
        num_imports~,
        local_count=count,
      )
    } else {
      None
    },
  )
  let has_cont_types = types_declare_continuation_gc_storage(module_.types[:])
  let cont_gc_type_mask = if has_cont_types {
    FixedArray::makei(module_.types.length(), idx => {
      match module_.types[idx].composite {
        Struct(st) =>
          st.fields.any(f => {
            f.storage_type is Val(ty) && ty.is_continuation_ref()
          })
        Array(arr) =>
          arr.element.storage_type is Val(ty) && ty.is_continuation_ref()
        Func(_) | Cont(_) => false
      }
    })
  } else {
    []
  }
  let uses_cont_gc = Ref(
    if has_cont_types {
      detect_continuation_gc_storage(module_)
    } else {
      false
    },
  )
  let (decl_units, decl_depth) = measure_declaration_compilation_units(module_)
  let units = Ref(decl_units)
  let max_depth = Ref(decl_depth)
  let stream_ctx : ValidationContext = {
    ..validation_ctx,
    locals: [],
    labels: [],
    returns: [],
    local_init: [],
    local_init_undo: [],
  }
  let stream_stack = OperandStack(validation_ctx.subtyping_ctx)
  let stream_frames : Array[FlatStreamFrame] = []
  skeleton.scan_all_function_bodies_fast(fn(
    i,
    locals,
    stream,
    format_last_leaf,
  ) raise Error {
    let func_idx = num_imports + i
    let type_idx = validation_ctx.funcs[func_idx]
    if type_idx < 0 || type_idx >= validation_ctx.types.length() {
      raise decorate_validation_error(
        InvalidTypeIndex(type_idx),
        with_context,
        func_idx~,
      )
    }
    let func_type = validation_ctx.get_func_type(type_idx)
    validate_streamed_function(
      stream_ctx,
      stream_stack,
      stream_frames,
      func_type,
      locals,
      stream,
      format_last_leaf,
      func_idx=if with_context { Some(func_idx) } else { None },
      i,
      effects,
      mutated_tables,
      cont_gc_type_mask,
      uses_cont_gc,
      units,
      max_depth,
    )
  }) catch {
    @parser.ParserError::_ as err => raise Parse(err)
    ValidationError::_ as err => raise Validate(err)
    other => raise Validate(TypeMismatch(other.to_string()))
  }
  let name_units = skeleton.measure_function_name_units() catch {
    err => raise Parse(err)
  }
  let canonical = ReadOnlyArray::from_array(
    validation_ctx.subtyping_ctx.canonical1.to_owned(),
  )
  let mutated_readonly = ReadOnlyArray::from_array(
    Array::makei(mutated_tables.length(), i => mutated_tables[i]),
  )
  let lazy_bodies : LazyValidatedBodies = {
    validation_ctx,
    skeleton,
    decoded_codes: FixedArray::make(count, None),
    decoded_sources: FixedArray::make(count, None),
    bodies_prevalidated: true,
    mutated_tables: Some(mutated_readonly),
    function_effects: effects.val.map(collector => collector.finish()),
    all_codes_materialized: count == 0,
    names_materialized: false,
  }
  make_validated_module(
    module_,
    features,
    required_feature_bits=validation_ctx.used_features.val,
    canonical~,
    compilation_summary=Some((units.val + name_units, max_depth.val)),
    uses_continuation_gc_storage_hint=Some(uses_cont_gc.val),
    lazy_bodies=Some(lazy_bodies),
  ) catch {
    err => raise Validate(decorate_validation_error(err, with_context))
  }
}

///|
fn ValidatedModule::materialize_one_code_with_sources_checked(
  self : ValidatedModule,
  index : Int32,
  capture_sources~ : Bool,
  retain~ : Bool = true,
) -> (@types.FunctionCode, ReadOnlyArray[@types.InstructionSource]) raise ValidationError {
  let count = self.funcs_view.length()
  guard index >= 0 && index < count else { raise InvalidFunctionIndex(index) }
  let empty_sources : ReadOnlyArray[@types.InstructionSource] = []
  match self.lazy_bodies {
    None =>
      if index < self.module_.codes.length() {
        (self.module_.codes[index], empty_sources)
      } else {
        raise InvalidFunctionIndex(index)
      }
    Some(deferred) => {
      if deferred.decoded_codes[index] is Some(code) {
        if !capture_sources {
          return (
            code,
            deferred.decoded_sources[index].unwrap_or(empty_sources),
          )
        }
        if deferred.decoded_sources[index] is Some(sources) {
          return (code, sources)
        }
      }
      let (code, raw_sources) = deferred.skeleton.decode_function_body_with_sources(
        index,
        capture_sources~,
        charge_work=!deferred.bodies_prevalidated &&
          deferred.decoded_codes[index] is None,
      ) catch {
        err =>
          raise TypeMismatch("malformed lazy function body \{index}: \{err}")
      }
      if !deferred.bodies_prevalidated {
        let type_idx = self.funcs_view[index]
        let func_type = self.module_.validated_func_type_at(type_idx)
        validate_function(deferred.validation_ctx, func_type, code)
      }
      let sources = if raw_sources.is_empty() {
        empty_sources
      } else {
        ReadOnlyArray::from_array(raw_sources)
      }
      if retain || !deferred.bodies_prevalidated {
        deferred.decoded_codes[index] = Some(code)
        if capture_sources {
          deferred.decoded_sources[index] = Some(sources)
        }
      }
      (code, sources)
    }
  }
}

///|
fn ValidatedModule::materialize_one_code_checked(
  self : ValidatedModule,
  index : Int32,
) -> @types.FunctionCode raise ValidationError {
  self.materialize_one_code_with_sources_checked(index, capture_sources=false).0
}

///|
fn ValidatedModule::materialize_all_codes_checked(
  self : ValidatedModule,
) -> Unit raise ValidationError {
  guard self.lazy_bodies is Some(deferred) && !deferred.all_codes_materialized else {
    return
  }
  let count = self.funcs_view.length()
  let codes : Array[@types.FunctionCode] = Array(capacity=count)
  for i in 0..<count {
    codes.push(self.materialize_one_code_checked(i))
  }
  self.module_.codes.clear()
  self.module_.codes.append(codes)
  deferred.all_codes_materialized = true
}

///|
fn ValidatedModule::materialize_all_names_checked(
  self : ValidatedModule,
) -> Unit raise ValidationError {
  guard self.lazy_bodies is Some(deferred) && !deferred.names_materialized else {
    return
  }
  let names = deferred.skeleton.decode_all_function_names() catch {
    err => raise TypeMismatch("function name decoding limit exceeded: \{err}")
  }
  for index, name in names {
    self.module_.func_names.set(index, name)
  }
  deferred.names_materialized = true
}

///|
/// Materialize and return a complete detached `@types.Module` snapshot, raising
/// `ValidationError` if any deferred function body or name slice violates
/// `ParseLimits` or WebAssembly validation.
pub fn ValidatedModule::try_snapshot(
  self : ValidatedModule,
) -> @types.Module raise ValidationError {
  self.materialize_all_codes_checked()
  self.materialize_all_names_checked()
  self.module_.snapshot()
}

///|
pub fn ValidatedModule::snapshot(self : ValidatedModule) -> @types.Module {
  self.try_snapshot() catch {
    _ => self.declaration_snapshot()
  }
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
/// Copy module-level declarations including local function type indices (`funcs`)
/// without duplicating per-function code bodies or debug function-name maps.
pub fn ValidatedModule::header_snapshot(
  self : ValidatedModule,
) -> @types.Module {
  { ..self.declaration_snapshot(), funcs: self.module_.funcs.copy(), }
}

///|
/// Return true when Section-10 function bodies are still stored lazily in a
/// backing `ModuleSkeleton` rather than materialized in memory.
pub fn ValidatedModule::has_lazy_bodies(self : ValidatedModule) -> Bool {
  self.lazy_bodies is Some(deferred) && !deferred.all_codes_materialized
}

///|
/// Return true when this evidence retains a backing `ModuleSkeleton` from
/// which per-function `InstructionSource` offsets can be decoded on demand,
/// even after `snapshot()` has materialized all `FunctionCode` bodies.
pub fn ValidatedModule::has_source_skeleton(self : ValidatedModule) -> Bool {
  self.lazy_bodies is Some(_)
}

///|
/// Only the streaming validator has checked every body. Trusted-cache
/// skeletons still require checked function materialization on first use.
pub fn ValidatedModule::prevalidated_flat_body(
  self : ValidatedModule,
  index : Int32,
) -> @parser.FlatBody? raise ValidationError {
  guard self.lazy_bodies is Some(deferred) && deferred.bodies_prevalidated else {
    return None
  }
  guard index >= 0 && index < self.funcs_view.length() else {
    raise InvalidFunctionIndex(index)
  }
  Some(deferred.skeleton.decode_flat_function_body(index, charge_work=false)) catch {
    err => raise TypeMismatch("malformed lazy function body \{index}: \{err}")
  }
}

///|
/// Return the raw Section-10 byte length of local function `index` when backed
/// by a `ModuleSkeleton`, or `0` when unavailable.
pub fn ValidatedModule::function_body_byte_length(
  self : ValidatedModule,
  index : Int32,
) -> Int32 {
  match self.lazy_bodies {
    Some(deferred) => deferred.skeleton.function_body_byte_length(index)
    None => 0
  }
}

///|
/// Precomputed whole-module mutated-table mask (`table.set`/`grow`/`fill`/`init`/`copy`)
/// recorded during streaming Section-10 validation, if available.
pub fn ValidatedModule::mutated_tables(
  self : ValidatedModule,
) -> ReadOnlyArray[Bool]? {
  match self.lazy_bodies {
    Some(deferred) => deferred.mutated_tables
    None => None
  }
}

///|
/// Local effects collected during streaming validation, within the analysis budget.
pub fn ValidatedModule::function_effects(
  self : ValidatedModule,
) -> @function_effects.FunctionEffectSummary? {
  self.lazy_bodies.bind(bodies => bodies.function_effects)
}

///|
/// Stream prevalidated Section-10 function bodies without allocating ASTs,
/// stopping early when any visitor callback returns `false`. Returns `false` if
/// this module is not backed by prevalidated `ModuleSkeleton` slices or if the
/// visitor requested an early stop.
pub fn ValidatedModule::scan_prevalidated_bodies(
  self : ValidatedModule,
  on_body : (
    Int32,
    ((@parser.ScannedControlOp) -> Bool, (@types.Instruction) -> Bool) -> Bool,
  ) -> Bool,
) -> Bool {
  match self.lazy_bodies {
    Some(deferred) if deferred.bodies_prevalidated =>
      deferred.skeleton.scan_prevalidated_function_bodies(on_body)
    _ => false
  }
}

///|
/// On-demand lookup of a defined function's validated code, immutable parser
/// `InstructionSource` table, type index, and signature.
pub fn ValidatedModule::function_with_sources_checked(
  self : ValidatedModule,
  index : Int32,
  capture_sources~ : Bool = true,
  retain~ : Bool = true,
) -> (
  @types.FunctionCode,
  ReadOnlyArray[@types.InstructionSource],
  Int32,
  @types.FuncType,
) raise ValidationError {
  let (code, sources) = self.materialize_one_code_with_sources_checked(
    index,
    capture_sources~,
    retain~,
  )
  let type_index = self.funcs_view[index]
  (code, sources, type_index, self.module_.validated_func_type_at(type_index))
}

///|
pub fn ValidatedModule::uses_continuation_gc_storage(
  self : ValidatedModule,
) -> Bool {
  self.uses_continuation_gc_storage
}

///|
/// Checked lookup of a defined function's validated code and signature,
/// propagating `ValidationError` when a deferred Section-10 body is invalid.
pub fn ValidatedModule::function_checked(
  self : ValidatedModule,
  index : Int32,
) -> (@types.FunctionCode, Int32, @types.FuncType) raise ValidationError {
  let code = self.materialize_one_code_checked(index)
  let type_index = self.funcs_view[index]
  (code, type_index, self.module_.validated_func_type_at(type_index))
}

///|
pub fn ValidatedModule::function(
  self : ValidatedModule,
  index : Int32,
) -> (@types.FunctionCode, Int32, @types.FuncType)? {
  Some(self.function_checked(index)) catch {
    _ => None
  }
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
  self.materialize_all_names_checked() catch {
    _ => ()
  }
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
    return deferred.skeleton.lookup_function_name(index)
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
