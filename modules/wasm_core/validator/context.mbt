///|
/// Zero-allocation representation of block parameter/result and branch label signatures.
#valtype
priv enum LabelTypes {
  Zero
  One(@types.ValueType)
  FuncParams(Int32)
  FuncResults(Int32)
  Returns
  AstBlock(@types.BlockType, Bool)
}

///|
/// Kind of control structure for label resolution
#valtype
priv enum LabelKind {
  BlockLabel // br jumps to end, uses results
  LoopLabel // br jumps to start, uses params
}

///|
/// Validation context for a module
priv struct ValidationContext {
  features : WasmFeatures
  used_features : Ref[Int32]
  bulk_memory : Bool
  stack_switching : Bool
  types : Array[@types.SubType] // GC: now stores SubType
  funcs : Array[Int32] // type indices
  tables : Array[@types.TableType]
  mems : Array[@types.MemoryType]
  globals : Array[@types.GlobalType]
  tags : Array[@types.FuncType] // Control tags may also return values when stack switching is enabled.
  elems : Array[@types.ValueType] // element segment types
  data_count : Int32 // number of data segments
  locals : Array[@types.ValueType] // current function's locals
  labels : Array[LabelTypes] // label stack for control flow
  mut returns : ReadOnlyArray[@types.ValueType] // current function's return types
  local_init : Array[Bool] // tracks which locals have been initialized (for non-nullable refs)
  local_init_undo : Array[Int32] // undo log of false->true local_init indices
  declared_funcs : @hashset.HashSet[Int32] // functions declared in elem/global (for ref.func validation)
  subtyping_ctx : @types.SubtypingContext // for subtype checking
}

// Type-kind lookups.
//
// Each is partial twice over: the index may be out of range, and the type it
// names may be of another kind. These used to be spelled as total functions
// returning the type directly, which left `abort` as the only way to handle
// either case — so a module naming a func type in `struct.get` killed the
// process instead of being rejected. Callers had noticed: three of them
// discarded the result and kept the call purely for that abort, which made
// the crash the validation rule.
//
// Raising says the same thing where the caller can act on it. Every caller
// already raises `ValidationError`, so nothing here needs a new channel; the
// error simply stops being fatal.

///|
/// Get an already-validated function type at `idx`.
fn ValidationContext::fast_func_type(
  self : ValidationContext,
  idx : Int32,
) -> @types.FuncType {
  match self.types[idx].composite {
    Func(ft) => ft
    _ => abort("expected validated function type")
  }
}

///|
fn ValidationContext::resolve_label_types(
  self : ValidationContext,
  label_idx : Int32,
) -> LabelTypes raise ValidationError {
  let len = self.labels.length()
  if label_idx < 0 || label_idx > len {
    raise InvalidLabelIndex(label_idx)
  }
  if label_idx == len {
    Returns
  } else {
    self.labels[len - 1 - label_idx]
  }
}

///|
fn ValidationContext::rewind_local_init(
  self : ValidationContext,
  mark : Int32,
) -> Unit {
  while self.local_init_undo.length() > mark {
    let last = self.local_init_undo.length() - 1
    let idx = self.local_init_undo[last]
    self.local_init_undo.truncate(last)
    self.local_init[idx] = false
  }
}

///|
fn ast_block_types(
  ctx : ValidationContext,
  bt : @types.BlockType,
  is_results : Bool,
) -> ReadOnlyArray[@types.ValueType] {
  if is_results {
    match bt {
      MultiValue(types) | InlineType(_, types) => types
      TypeIndex(idx) => ctx.fast_func_type(idx).results
      Value(t) => [t]
      Empty => []
    }
  } else {
    match bt {
      InlineType(params, _) => params
      TypeIndex(idx) => ctx.fast_func_type(idx).params
      Empty | Value(_) | MultiValue(_) => []
    }
  }
}

///|
fn LabelTypes::length(self : LabelTypes, ctx : ValidationContext) -> Int32 {
  match self {
    Zero => 0
    One(_) => 1
    FuncParams(idx) => ctx.fast_func_type(idx).params.length()
    FuncResults(idx) => ctx.fast_func_type(idx).results.length()
    Returns => ctx.returns.length()
    AstBlock(bt, is_results) => ast_block_types(ctx, bt, is_results).length()
  }
}

///|
fn LabelTypes::at(
  self : LabelTypes,
  ctx : ValidationContext,
  index : Int32,
) -> @types.ValueType {
  match self {
    Zero => abort("LabelTypes::at on empty signature")
    One(t) => t
    FuncParams(idx) => ctx.fast_func_type(idx).params[index]
    FuncResults(idx) => ctx.fast_func_type(idx).results[index]
    Returns => ctx.returns[index]
    AstBlock(bt, is_results) => ast_block_types(ctx, bt, is_results)[index]
  }
}

///|
fn LabelTypes::pop_all(
  self : LabelTypes,
  ctx : ValidationContext,
  stack : OperandStack,
) -> Unit raise ValidationError {
  match self {
    Zero => ()
    One(t) => stack.pop(t)
    FuncParams(idx) => {
      let arr = ctx.fast_func_type(idx).params
      for i = arr.length() - 1; i >= 0; i = i - 1 {
        stack.pop(arr[i])
      }
    }
    FuncResults(idx) => {
      let arr = ctx.fast_func_type(idx).results
      for i = arr.length() - 1; i >= 0; i = i - 1 {
        stack.pop(arr[i])
      }
    }
    Returns => {
      let arr = ctx.returns
      for i = arr.length() - 1; i >= 0; i = i - 1 {
        stack.pop(arr[i])
      }
    }
    AstBlock(bt, is_results) => {
      let arr = ast_block_types(ctx, bt, is_results)
      for i = arr.length() - 1; i >= 0; i = i - 1 {
        stack.pop(arr[i])
      }
    }
  }
}

///|
fn LabelTypes::push_all(
  self : LabelTypes,
  ctx : ValidationContext,
  stack : OperandStack,
) -> Unit {
  match self {
    Zero => ()
    One(t) => stack.push(t)
    FuncParams(idx) =>
      for t in ctx.fast_func_type(idx).params[:] {
        stack.push(t)
      }
    FuncResults(idx) =>
      for t in ctx.fast_func_type(idx).results[:] {
        stack.push(t)
      }
    Returns =>
      for t in ctx.returns[:] {
        stack.push(t)
      }
    AstBlock(bt, is_results) =>
      for t in ast_block_types(ctx, bt, is_results)[:] {
        stack.push(t)
      }
  }
}

///|
fn LabelTypes::pop_prefix(
  self : LabelTypes,
  ctx : ValidationContext,
  stack : OperandStack,
) -> Unit raise ValidationError {
  match self {
    Zero | One(_) => ()
    FuncParams(idx) => {
      let arr = ctx.fast_func_type(idx).params
      for i = arr.length() - 2; i >= 0; i = i - 1 {
        stack.pop(arr[i])
      }
    }
    FuncResults(idx) => {
      let arr = ctx.fast_func_type(idx).results
      for i = arr.length() - 2; i >= 0; i = i - 1 {
        stack.pop(arr[i])
      }
    }
    Returns => {
      let arr = ctx.returns
      for i = arr.length() - 2; i >= 0; i = i - 1 {
        stack.pop(arr[i])
      }
    }
    AstBlock(bt, is_results) => {
      let arr = ast_block_types(ctx, bt, is_results)
      for i = arr.length() - 2; i >= 0; i = i - 1 {
        stack.pop(arr[i])
      }
    }
  }
}

///|
fn LabelTypes::push_prefix(
  self : LabelTypes,
  ctx : ValidationContext,
  stack : OperandStack,
) -> Unit {
  match self {
    Zero | One(_) => ()
    FuncParams(idx) => {
      let arr = ctx.fast_func_type(idx).params
      for i in 0..<(arr.length() - 1) {
        stack.push(arr[i])
      }
    }
    FuncResults(idx) => {
      let arr = ctx.fast_func_type(idx).results
      for i in 0..<(arr.length() - 1) {
        stack.push(arr[i])
      }
    }
    Returns => {
      let arr = ctx.returns
      for i in 0..<(arr.length() - 1) {
        stack.push(arr[i])
      }
    }
    AstBlock(bt, is_results) => {
      let arr = ast_block_types(ctx, bt, is_results)
      for i in 0..<(arr.length() - 1) {
        stack.push(arr[i])
      }
    }
  }
}

///|
/// Get the function type at `idx`, or reject the module.
fn ValidationContext::get_func_type(
  self : ValidationContext,
  idx : Int32,
) -> @types.FuncType raise ValidationError {
  if idx < 0 || idx >= self.types.length() {
    raise InvalidTypeIndex(idx)
  }
  match self.types[idx].composite {
    Func(ft) => ft
    _ => raise TypeMismatch("type at index \{idx} is not a function type")
  }
}

///|
/// Get the struct type at `idx`, or reject the module.
fn ValidationContext::get_struct_type(
  self : ValidationContext,
  idx : Int32,
) -> @types.StructType raise ValidationError {
  if idx < 0 || idx >= self.types.length() {
    raise InvalidTypeIndex(idx)
  }
  match self.types[idx].composite {
    Struct(st) => st
    _ => raise TypeMismatch("type at index \{idx} is not a struct type")
  }
}

///|
/// Get the array type at `idx`, or reject the module.
fn ValidationContext::get_array_type(
  self : ValidationContext,
  idx : Int32,
) -> @types.ArrayType raise ValidationError {
  if idx < 0 || idx >= self.types.length() {
    raise InvalidTypeIndex(idx)
  }
  match self.types[idx].composite {
    Array(at) => at
    _ => raise TypeMismatch("type at index \{idx} is not an array type")
  }
}

///|
/// Convert StorageType to ValueType for validation
fn storage_type_to_value_type(
  storage_type : @types.StorageType,
) -> @types.ValueType {
  match storage_type {
    Val(vt) => vt
    Packed(_) => I32 // Packed types are accessed as i32
  }
}

///|
/// Collect all value types referenced in a SubType (for validation)
fn collect_value_types_from_subtype(
  subtype : @types.SubType,
) -> Array[@types.ValueType] {
  let result : Array[@types.ValueType] = []
  match subtype.composite {
    Cont(_) => ()
    Func(ft) => {
      result.append(ft.params)
      result.append(ft.results)
    }
    Struct(st) =>
      for field in st.fields {
        match field.storage_type {
          Val(vt) => result.push(vt)
          Packed(_) => () // i8/i16 don't contain type indices
        }
      }
    Array(at) =>
      match at.element.storage_type {
        Val(vt) => result.push(vt)
        Packed(_) => ()
      }
  }
  result
}

///|
/// Collect function indices referenced by ref.func in an instruction sequence
fn collect_declared_funcs(
  instrs : ArrayView[@types.Instruction],
  declared : @hashset.HashSet[Int32],
) -> Unit {
  for instr in instrs {
    if instr is RefFunc(func_idx) {
      declared.insert(func_idx)
    }
  }
}

///|
fn WasmFeatures::check_declared_type(
  self : WasmFeatures,
  ty : @types.ValueType,
  section : String,
  index : Int32,
) -> Unit raise ValidationError {
  self.check_type(ty) catch {
    DisabledFeature(name, _) =>
      raise DisabledFeature(name, Some("\{section}[\{index}]: \{ty}"))
    error => raise error
  }
}

///|
fn ValidationContext::ValidationContext(
  mod : @types.Module,
  features~ : WasmFeatures = WasmFeatures(),
  skip_codes_check~ : Bool = false,
) -> ValidationContext raise ValidationError {
  let stack_switching = features.stack_switching
  if !skip_codes_check && mod.funcs.length() != mod.codes.length() {
    raise TypeMismatch("function and code section lengths differ")
  }
  if !mod.type_rec_groups.is_empty() &&
    mod.type_rec_groups.length() != mod.types.length() {
    raise TypeMismatch("recursive group map length differs from type section")
  }
  // A recursive group occupies one contiguous range in the type index space.
  let groups : @hashset.HashSet[Int32] = HashSet([])
  let mut previous_group = -1
  for index, group in mod.type_rec_groups {
    guard group >= 0 else { raise TypeMismatch("negative recursive group ID") }
    if group == previous_group && !features.gc {
      raise DisabledFeature("gc", Some("type[\{index}]: recursive group"))
    }
    if group != previous_group {
      guard !groups.contains(group) else {
        raise TypeMismatch("non-contiguous recursive group")
      }
      groups.insert(group)
      previous_group = group
    }
  }
  for index, subtype in mod.types {
    if !features.gc {
      let kind = match subtype.composite {
        Struct(_) => Some("struct")
        Array(_) => Some("array")
        _ if !subtype.final_ || !subtype.supertypes.is_empty() =>
          Some("subtype")
        _ => None
      }
      if kind is Some(kind) {
        raise DisabledFeature("gc", Some("type[\{index}]: \{kind}"))
      }
    }
    if !features.multi_value &&
      subtype.composite is Func(ft) &&
      ft.results.length() > 1 {
      raise DisabledFeature(
        "multi-value",
        Some("type[\{index}]: multiple results"),
      )
    }
    guard subtype.supertypes.length() <= 1 else {
      raise TypeMismatch("multiple supertypes are not supported by Core Wasm")
    }
    for parent in subtype.supertypes {
      guard parent >= 0 && parent < index else {
        raise TypeMismatch("supertypes must be defined before subtypes")
      }
    }
    // A continuation names a signature by index. It declares no funcref value.
    if subtype.composite is Cont(target) {
      validate_type_reference(target, index, mod.type_rec_groups, features.gc)
    }
    for type_ in collect_value_types_from_subtype(subtype) {
      features.check_declared_type(type_, "type", index)
      validate_value_type(type_, mod.types, stack_switching~)
      if referenced_type_index(type_) is Some(target) {
        validate_type_reference(target, index, mod.type_rec_groups, features.gc)
      }
    }
  }
  for data in mod.datas {
    guard data.memory_idx >= -1 else {
      raise InvalidMemoryIndex(data.memory_idx)
    }
  }
  // Collect function types (imports + defined functions)
  let funcs : Array[Int32] = []
  for imp in mod.imports {
    if imp.desc is Func(type_idx) {
      funcs.push(type_idx)
    }
  }
  funcs.append(mod.funcs)
  for index in funcs {
    guard index >= 0 && index < mod.types.length() else {
      raise InvalidTypeIndex(index)
    }
    guard mod.types[index].composite is Func(_) else {
      raise TypeMismatch("function declaration must name a function type")
    }
  }
  // Collect tables
  let tables : Array[@types.TableType] = []
  for imp in mod.imports {
    if imp.desc is Table(table_type) {
      tables.push(table_type)
    }
  }
  for table in mod.tables {
    tables.push(table.type_)
  }
  // Collect memories
  let mems : Array[@types.MemoryType] = []
  for imp in mod.imports {
    if imp.desc is Memory(mem_type) {
      mems.push(mem_type)
    }
  }
  mems.append(mod.memories)
  if mems.length() > 1 && !features.multi_memory {
    raise DisabledFeature("multi-memory", Some("memory[1]"))
  }
  for i, mem in mems {
    if mem.is_memory64 && !features.memory64 {
      raise DisabledFeature("memory64", Some("memory[\{i}]"))
    }
    if mem.is_shared && !features.shared_memory {
      raise DisabledFeature("shared-memory", Some("memory[\{i}]"))
    }
    if mem.page_size_log2 != 16 && !features.custom_page_sizes {
      raise DisabledFeature("custom-page-sizes", Some("memory[\{i}]"))
    }
  }
  // Collect globals
  let globals : Array[@types.GlobalType] = []
  for imp in mod.imports {
    if imp.desc is Global(global_type) {
      if global_type.mutable && !features.mutable_globals {
        raise DisabledFeature(
          "mutable-globals",
          Some("import '\{imp.mod_name}.\{imp.name}'"),
        )
      }
      globals.push(global_type)
    }
  }
  for global in mod.globals {
    globals.push(global.type_)
  }
  for i, global in globals {
    features.check_declared_type(global.value_type, "global", i)
    validate_value_type(global.value_type, mod.types, stack_switching~)
  }
  if tables.length() > 1 && !features.reference_types {
    raise DisabledFeature("reference-types", Some("table[1]"))
  }
  for i, table in tables {
    if table.is_table64 && !features.memory64 {
      raise DisabledFeature("memory64", Some("table[\{i}]"))
    }
    if table.elem_type != FuncRef {
      features.check_declared_type(table.elem_type, "table", i)
    }
    validate_value_type(table.elem_type, mod.types, stack_switching~)
    guard (match table.elem_type {
      I32 | I64 | F32 | F64 | V128 => false
      _ => true
    }) else {
      raise TypeMismatch("table element type must be a reference")
    }
    validate_table_limits(table.limits, is_table64=table.is_table64)
  }
  for i, element in mod.elems {
    // Index-form elements encode non-null RefFunc entries even in MVP modules.
    if element.type_ != FuncRef &&
      !(element.type_ == RefFunc &&
      element.init.iter().all(expr => expr is [RefFunc(_)])) {
      features.check_declared_type(element.type_, "elem", i)
    }
    validate_value_type(element.type_, mod.types, stack_switching~)
  }
  // Collect elem segment types
  let elems : Array[@types.ValueType] = [ for elem in mod.elems => elem.type_ ]
  // Collect tags (imports + defined tags)
  // A tag names a function type. One that names a struct or array is a
  // module to reject here, where the context is still being built, rather
  // than a crash on the way in.
  let tags : Array[@types.FuncType] = []
  fn tag_type(type_idx : Int32) -> @types.FuncType raise ValidationError {
    if !features.exceptions {
      raise DisabledFeature("exceptions", Some("tag[\{tags.length()}]"))
    }
    guard mod.func_type_at(type_idx) is Some(ft) else {
      raise TypeMismatch("tag type at index \{type_idx} is not a function type")
    }
    if !stack_switching && !ft.results.is_empty() {
      raise TypeMismatch("tag results require stack switching")
    }
    ft
  }

  for imp in mod.imports {
    if imp.desc is Tag(type_idx) {
      tags.push(tag_type(type_idx))
    }
  }
  for tag in mod.tags {
    tags.push(tag_type(tag.type_idx))
  }

  // Collect declared functions from elem segments and global inits
  let declared_funcs : @hashset.HashSet[Int32] = HashSet([])
  // Functions referenced in element segments
  for elem in mod.elems {
    for init in elem.init {
      collect_declared_funcs(init, declared_funcs)
    }
  }
  // Functions referenced in global initializers
  for global in mod.globals {
    collect_declared_funcs(global.init, declared_funcs)
  }
  // Exported functions are declared and can be referenced by ref.func.
  for exp in mod.exports {
    if exp.desc is Func(func_idx) {
      declared_funcs.insert(func_idx)
    }
  }
  let canonical = @types.compute_canonical_type_indices(
    mod.types,
    type_rec_groups=mod.type_rec_groups,
  )
  {
    types: mod.types,
    funcs,
    tables,
    mems,
    globals,
    tags,
    elems,
    features,
    used_features: Ref(0),
    bulk_memory: features.bulk_memory,
    stack_switching,
    data_count: mod.datas.length(),
    locals: [],
    labels: [],
    returns: [],
    local_init: [],
    local_init_undo: [],
    declared_funcs,
    subtyping_ctx: @types.SubtypingContext::same_module(
      mod.types,
      rec_groups=mod.type_rec_groups,
      canonical~,
    ),
  }
}

///|
/// Check if a value type is a non-nullable reference type
fn is_non_nullable_ref(ty : @types.ValueType) -> Bool {
  match ty {
    RefFunc
    | RefExtern
    | RefFuncTyped(_)
    | RefCont
    | RefNoCont
    | RefContTyped(_) => true
    _ => false
  }
}

///|
/// Check if a value type is any reference type (nullable or non-nullable)
fn is_ref_type(ty : @types.ValueType) -> Bool {
  match ty {
    FuncRef
    | ExternRef
    | RefFunc
    | RefExtern
    | RefFuncTyped(_)
    | RefNullFuncTyped(_)
    | ContRef
    | RefCont
    | RefNoCont
    | NullContRef
    | RefContTyped(_)
    | RefNullContTyped(_) => true
    _ => false
  }
}

///|
/// Validate that any type indices in a value type are valid
fn validate_value_type(
  ty : @types.ValueType,
  types : ArrayView[@types.SubType],
  stack_switching~ : Bool = false,
) -> Unit raise ValidationError {
  if ty.is_continuation_ref() && !stack_switching {
    raise DisabledFeature("stack-switching", None)
  }
  let idx = referenced_type_index(ty)
  if idx is Some(i) && (i < 0 || i >= types.length()) {
    raise InvalidTypeIndex(i)
  }
  if idx is Some(i) {
    let matches = match (ty, types[i].composite) {
      (RefFuncTyped(_) | RefNullFuncTyped(_), Func(_)) => true
      (RefContTyped(_) | RefNullContTyped(_), Cont(_)) => true
      (RefStruct(_) | RefNullStruct(_), Struct(_)) => true
      (RefArray(_) | RefNullArray(_), Array(_)) => true
      _ => false
    }
    if !matches {
      raise TypeMismatch("reference type does not match the indexed type kind")
    }
  }
}

///|
fn referenced_type_index(ty : @types.ValueType) -> Int32? {
  match ty {
    RefFuncTyped(i)
    | RefNullFuncTyped(i)
    | RefContTyped(i)
    | RefNullContTyped(i) => Some(i)
    // Ref(Null)Struct/Array(-1) are abstract heap types, not forward refs.
    RefStruct(i) | RefNullStruct(i) => if i == -1 { None } else { Some(i) }
    RefArray(i) | RefNullArray(i) => if i == -1 { None } else { Some(i) }
    _ => None
  }
}

///|
/// An implicit singleton group can still be recursive through its signature.
fn validate_type_reference(
  ref_idx : Int32,
  type_idx : Int32,
  type_rec_groups : Array[Int32],
  gc : Bool,
) -> Unit raise ValidationError {
  if ref_idx == type_idx && !gc {
    raise DisabledFeature("gc", Some("type[\{type_idx}]: recursive group"))
  }
  if ref_idx > type_idx {
    // Must be in the same rec group
    if type_idx < type_rec_groups.length() && ref_idx < type_rec_groups.length() {
      if type_rec_groups[type_idx] != type_rec_groups[ref_idx] {
        raise UnknownType(ref_idx)
      }
    } else {
      // Type index out of bounds - this is an unknown type
      raise UnknownType(ref_idx)
    }
  }
}
