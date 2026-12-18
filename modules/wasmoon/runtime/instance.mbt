///|
priv struct ValidatedNamesRef(@validator.ValidatedModule?)

///|
impl Debug for ValidatedNamesRef with fn to_repr(_self) {
  Repr::literal("ValidatedNamesRef")
}

///|
/// Runtime instance of a WebAssembly module
#derive(Debug)
pub struct ModuleInstance {
  types : ReadOnlyArray[@types.SubType] // GC: now stores SubType
  type_rec_groups : ReadOnlyArray[Int32] // rec group IDs for each type
  canonical_type_indices : ReadOnlyArray[Int32] // canonical indices for structural equivalence
  priv mut store_idx : Int32 // index in the store's instances array, -1 if not registered
  mut func_addrs : ReadOnlyArray[Int32] // addresses into function store
  func_type_indices : ReadOnlyArray[Int32] // type indices for each function
  mut table_addrs : ReadOnlyArray[Int32] // indices into table store
  mut mem_addrs : ReadOnlyArray[Int32] // indices into memory store
  mut global_addrs : ReadOnlyArray[Int32] // indices into global store
  tag_addrs : ReadOnlyArray[Int32] // indices into tag store
  mut exports : ReadOnlyArray[@types.Export]
  priv elem_values : Array[Array[@types.Value]]
  elem_segments : ReadOnlyArray[@types.Element]
  data_segments : ReadOnlyArray[@types.Data]
  priv dropped_elems : FixedArray[Bool] // true if elem segment has been dropped
  priv dropped_datas : FixedArray[Bool] // true if data segment has been dropped
  priv mut owner : Ref[Bool]?
  priv validated_names : ValidatedNamesRef
  priv function_names : Map[Int32, String]
  priv callable_mask : ReadOnlyArray[Bool]
  priv local_func_base_addr : Int32
  priv imported_func_count : Int32
}

///|
/// Keep `Show` behavior while migrating from deprecated `derive(Show)` to
/// `derive(Debug)`.
pub impl Show for ModuleInstance with fn output(self, logger) {
  logger.write_string(@types.compact_show_repr(Repr(self).to_string()))
}

///|
pub fn ModuleInstance::ModuleInstance() -> ModuleInstance {
  {
    owner: None,
    validated_names: ValidatedNamesRef(None),
    function_names: Map([]),
    callable_mask: [],
    local_func_base_addr: -1,
    imported_func_count: 0,
    types: [],
    type_rec_groups: [],
    canonical_type_indices: [],
    store_idx: -1,
    func_addrs: [],
    func_type_indices: [],
    table_addrs: [],
    mem_addrs: [],
    global_addrs: [],
    tag_addrs: [],
    exports: [],
    elem_values: [],
    elem_segments: [],
    data_segments: [],
    dropped_elems: [],
    dropped_datas: [],
  }
}

///|
/// Immutable debug metadata copied from the validated module snapshot.
pub fn ModuleInstance::function_name(
  self : ModuleInstance,
  index : Int32,
) -> String? {
  match self.validated_names.0 {
    Some(validated) => validated.function_name(index)
    None => self.function_names.get(index)
  }
}

///|
/// Mask over module function indices (`imports + local funcs`) that may escape
/// as callable references or exports. Empty when unconstrained (host instances).
pub fn ModuleInstance::callable_function_mask(
  self : ModuleInstance,
) -> ReadOnlyArray[Bool] {
  self.callable_mask
}

///|
#cfg(target="native")
fn Store::is_func_callable(self : Store, address : Int32) -> Bool {
  if address < 0 || address >= self.func_owners.length() {
    return false
  }
  match self.func_owners[address] {
    Module(inst_idx) => {
      guard inst_idx >= 0 && inst_idx < self.instances.length() else {
        return true
      }
      let inst = self.instances[inst_idx]
      if inst.local_func_base_addr >= 0 && !inst.callable_mask.is_empty() {
        let local_count = inst.func_addrs.length() - inst.imported_func_count
        let local_idx = address - inst.local_func_base_addr
        if local_idx >= 0 && local_idx < local_count {
          let mod_idx = inst.imported_func_count + local_idx
          if mod_idx < inst.callable_mask.length() {
            return inst.callable_mask[mod_idx]
          }
        }
      }
      true
    }
    HostFunc | Unowned => true
  }
}

// Type-kind lookups on an instance.
//
// An instance exists only after its module passed validation, so a type
// index used as a function type names one. That is a claim about wasmoon,
// not about the input, and the names now say so: `validated_` marks every
// caller that leans on validation having run (ISS-396).
//
// The bounds check is not redundant with that claim. Reaching it means an
// index arrived from somewhere validation does not cover, and saying so
// beats dying on an array access with nothing on either stream.

///|
/// The function type at `idx`, in an instance whose module passed validation.
pub fn ModuleInstance::validated_func_type_at(
  self : ModuleInstance,
  idx : Int32,
) -> @types.FuncType {
  guard idx >= 0 && idx < self.types.length() else {
    abort("validated instance has no type at index \{idx}")
  }
  match self.types[idx].composite {
    Func(ft) => ft
    _ => abort("validated instance has no function type at index \{idx}")
  }
}

///|
/// The struct type at `idx`, in an instance whose module passed validation.
pub fn ModuleInstance::validated_struct_type_at(
  self : ModuleInstance,
  idx : Int32,
) -> @types.StructType {
  guard idx >= 0 && idx < self.types.length() else {
    abort("validated instance has no type at index \{idx}")
  }
  match self.types[idx].composite {
    Struct(st) => st
    _ => abort("validated instance has no struct type at index \{idx}")
  }
}

///|
/// The array type at `idx`, in an instance whose module passed validation.
pub fn ModuleInstance::validated_array_type_at(
  self : ModuleInstance,
  idx : Int32,
) -> @types.ArrayType {
  guard idx >= 0 && idx < self.types.length() else {
    abort("validated instance has no type at index \{idx}")
  }
  match self.types[idx].composite {
    Array(at) => at
    _ => abort("validated instance has no array type at index \{idx}")
  }
}

///|
/// Retire evaluated element values as well as their guest-visible availability.
pub fn ModuleInstance::drop_element(
  self : ModuleInstance,
  index : Int32,
) -> Unit raise RuntimeError {
  self.ensure_live()
  guard index >= 0 && index < self.dropped_elems.length() else {
    raise UndefinedElement
  }
  self.dropped_elems[index] = true
  self.elem_values[index].clear()
  self.elem_values[index].shrink_to_fit()
}

///|
pub fn ModuleInstance::store_index(self : ModuleInstance) -> Int32 {
  self.store_idx
}

///|
pub fn Store::check_instance(
  self : Store,
  instance : ModuleInstance,
) -> Unit raise RuntimeError {
  self.ensure_open()
  guard instance.owner is Some(owner) else { raise InvalidHandle }
  guard physical_equal(owner, self.closed) else { raise ForeignStore }
  guard instance.store_idx >= 0 &&
    instance.store_idx < self.instances.length() &&
    physical_equal(self.instances[instance.store_idx], instance) else {
    raise InvalidHandle
  }
}

///|
pub fn ModuleInstance::element_dropped(
  self : ModuleInstance,
  index : Int32,
) -> Bool {
  self.store_idx < 0 ||
  self.owner is Some({ val: true, }) ||
  index < 0 ||
  index >= self.dropped_elems.length() ||
  self.dropped_elems[index]
}

///|
pub fn ModuleInstance::data_dropped(
  self : ModuleInstance,
  index : Int32,
) -> Bool {
  self.store_idx < 0 ||
  self.owner is Some({ val: true, }) ||
  index < 0 ||
  index >= self.dropped_datas.length() ||
  self.dropped_datas[index]
}

///|
pub fn ModuleInstance::drop_data(
  self : ModuleInstance,
  index : Int32,
) -> Unit raise RuntimeError {
  self.ensure_live()
  guard index >= 0 && index < self.dropped_datas.length() else {
    raise UndefinedElement
  }
  self.dropped_datas[index] = true
}

///|
pub fn ModuleInstance::element_values(
  self : ModuleInstance,
  index : Int32,
) -> ReadOnlyArray[@types.Value] raise RuntimeError {
  self.ensure_live()
  guard index >= 0 && index < self.elem_values.length() else {
    raise UndefinedElement
  }
  ReadOnlyArray::from_array(self.elem_values[index])
}

///|
/// Native integration: bind the instance's drop state without exposing mutable arrays.
pub fn[T : SegmentDropBinding] ModuleInstance::bind_native_segments(
  self : ModuleInstance,
  context : T,
) -> Unit {
  context.bind_segment_drop_flags(self.dropped_datas, self.dropped_elems)
}

///|
/// Publish a validated module's address maps into this Store.
/// Addresses are Store-local low-level integration indices, checked before publication.
pub fn Store::new_instance(
  self : Store,
  validated : @validator.ValidatedModule,
  func_addrs~ : ArrayView[Int32],
  table_addrs~ : ArrayView[Int32],
  mem_addrs~ : ArrayView[Int32],
  global_addrs~ : ArrayView[Int32],
  tag_addrs~ : ArrayView[Int32],
  elem_values~ : Array[Array[@types.Value]],
  admission? : InstanceAdmission,
) -> ModuleInstance raise RuntimeError {
  self.ensure_open()
  let admission = admission.unwrap_or_else(() => self.reserve_instance())
  self.check_instance_admission(admission, validated~)
  let mod_types = validated.types()
  let mod_rec_groups = validated.type_rec_groups()
  let mod_imports = validated.imports()
  let mod_funcs = validated.funcs()
  let mod_tables = validated.tables()
  let mod_memories = validated.memories()
  let mod_globals = validated.globals()
  let mod_exports = validated.exports()
  let mod_elems = validated.elems()
  let mod_datas = validated.datas()
  let mod_tags = validated.tags()
  let local_code_count = validated.local_function_count()
  let expected_functions : Array[Int32] = Array(
    capacity=mod_imports.length() + mod_funcs.length(),
  )
  let mut functions = local_code_count
  let mut tables = mod_tables.length()
  let mut memories = mod_memories.length()
  let mut globals = mod_globals.length()
  let mut tags = mod_tags.length()
  for import_ in mod_imports {
    match import_.desc {
      Func(index) => {
        functions += 1
        expected_functions.push(index)
      }
      Table(_) => tables += 1
      Memory(_) => memories += 1
      Global(_) => globals += 1
      Tag(_) => tags += 1
    }
  }
  for type_idx in mod_funcs {
    expected_functions.push(type_idx)
  }
  let func_type_indices = expected_functions
  guard func_addrs.length() == functions &&
    table_addrs.length() == tables &&
    mem_addrs.length() == memories &&
    global_addrs.length() == globals &&
    tag_addrs.length() == tags &&
    elem_values.length() == mod_elems.length() else {
    raise InvalidHandle
  }
  self.ensure_open()
  for address in func_addrs {
    if address < 0 || address >= self.funcs.length() {
      raise UndefinedElement
    }
  }
  for address in table_addrs {
    self.get_table(address) |> ignore
  }
  for address in mem_addrs {
    self.get_mem(address) |> ignore
  }
  for address in global_addrs {
    self.get_global(address) |> ignore
  }
  for address in tag_addrs {
    self.get_tag_type(address) |> ignore
  }
  for index, type_index in func_type_indices {
    let address = func_addrs[index]
    let expected = validated.validated_func_type_at(type_index)
    let matches = match self.get_func_owner(address) {
      Some(owner) =>
        @types.SubtypingContext::cross_module(
          owner.types,
          mod_types,
          rec_groups1=owner.type_rec_groups,
          rec_groups2=mod_rec_groups,
        ).is_subtype(self.get_func_type_idx(address), type_index)
      None => {
        let actual = self.get_func_type(address)
        physical_equal(actual, expected) || actual == expected
      }
    }
    guard matches else { raise TypeMismatch }
  }
  let imported_functions = functions - local_code_count
  let mut contiguous_local_base = if local_code_count > 0 {
    func_addrs[imported_functions]
  } else {
    -1
  }
  for index in 0..<local_code_count {
    let address = func_addrs[imported_functions + index]
    if contiguous_local_base >= 0 && address != contiguous_local_base + index {
      contiguous_local_base = -1
    }
    guard address >= 0 &&
      address < self.funcs.length() &&
      self.get_func_owner(address) is None &&
      self.funcs[address].matches_validated(validated, index) else {
      raise InvalidHandle
    }
  }
  // Only construct the snapshot lazily when reference-typed imported resources
  // or tags actually need cross-module type matching against `@types.Module`.
  let mut lazy_snapshot : @types.Module? = None
  fn target_module() -> @types.Module {
    match lazy_snapshot {
      Some(m) => m
      None => {
        let m = validated.declaration_snapshot()
        lazy_snapshot = Some(m)
        m
      }
    }
  }
  let expected_memories : Array[@types.MemoryType] = []
  let expected_tables : Array[@types.TableType] = []
  let expected_globals : Array[@types.GlobalType] = []
  let expected_tags : Array[Int32] = []
  for import_ in mod_imports {
    match import_.desc {
      Memory(type_) => expected_memories.push(type_)
      Table(type_) => expected_tables.push(type_)
      Global(type_) => expected_globals.push(type_)
      Tag(type_) => expected_tags.push(type_)
      Func(_) => ()
    }
  }
  for mem in mod_memories {
    expected_memories.push(mem)
  }
  for table in mod_tables {
    expected_tables.push(table.type_)
  }
  for global in mod_globals {
    expected_globals.push(global.type_)
  }
  for tag in mod_tags {
    expected_tags.push(tag.type_idx)
  }
  for index, expected in expected_memories {
    let memory = self.get_mem(mem_addrs[index])
    guard memory.is_memory64() == expected.is_memory64 &&
      memory.is_shared() == expected.is_shared &&
      memory.page_size_bytes() == 1L << expected.page_size_log2 &&
      expected.limits.import_mismatch(memory.get_limits64()) is None else {
      raise TypeMismatch
    }
  }
  for index, expected in expected_tables {
    let table = self.get_table(table_addrs[index])
    guard table.is_table64() == expected.is_table64 &&
      expected.limits.import_mismatch(table.get_limits64()) is None else {
      raise TypeMismatch
    }
    let elem_matches = if !expected.elem_type.is_reference() {
      table.get_elem_type() == expected.elem_type
    } else if table.binding.bind(b => b.type_instance) is None &&
      table.get_elem_type() == expected.elem_type {
      true
    } else {
      self.resource_value_type_matches(
        Table(table_addrs[index]),
        target_module(),
        table.get_elem_type(),
        expected.elem_type,
        invariant=true,
      )
    }
    guard elem_matches else { raise TypeMismatch }
  }
  for index, expected in expected_globals {
    let actual = self.get_global(global_addrs[index]).get_type()
    let val_matches = if !expected.value_type.is_reference() {
      actual.value_type == expected.value_type
    } else if self.globals[global_addrs[index]].binding.bind(b => {
        b.type_instance
      })
      is None &&
      actual.value_type == expected.value_type {
      true
    } else {
      self.resource_value_type_matches(
        Global(global_addrs[index]),
        target_module(),
        actual.value_type,
        expected.value_type,
        invariant=expected.mutable,
      )
    }
    guard actual.mutable == expected.mutable && val_matches else {
      raise TypeMismatch
    }
  }
  for index, expected in expected_tags {
    let addr = tag_addrs[index]
    guard self.tag_type_matches(
      addr,
      target_module(),
      expected,
      self.get_tag_type(addr),
    ) else {
      raise TypeMismatch
    }
  }
  let instance = {
    types: mod_types,
    type_rec_groups: mod_rec_groups,
    canonical_type_indices: validated.canonical_type_indices(),
    store_idx: -1,
    owner: None,
    validated_names: ValidatedNamesRef(Some(validated)),
    function_names: Map([]),
    callable_mask: validated.callable_function_mask(),
    local_func_base_addr: contiguous_local_base,
    imported_func_count: imported_functions,
    func_addrs: ReadOnlyArray::from_array(func_addrs),
    func_type_indices: ReadOnlyArray::from_array(func_type_indices),
    table_addrs: ReadOnlyArray::from_array(table_addrs),
    mem_addrs: ReadOnlyArray::from_array(mem_addrs),
    global_addrs: ReadOnlyArray::from_array(global_addrs),
    tag_addrs: ReadOnlyArray::from_array(tag_addrs),
    exports: mod_exports,
    elem_values: elem_values.map(fn(values) { values.copy() }),
    elem_segments: mod_elems,
    data_segments: mod_datas,
    dropped_elems: FixedArray::make(mod_elems.length(), false),
    dropped_datas: FixedArray::make(mod_datas.length(), false),
  }
  let index = self.register_instance(instance, admission~)
  if !instance.types.is_empty() {
    // A guest definition binds its own types. Raw host resources without a
    // type scope retain the scope of their first typed import.
    for address in table_addrs {
      self.record_resource_origin(self.tables[address].binding, index)
    }
    for address in global_addrs {
      self.record_resource_origin(self.globals[address].binding, index)
    }
  }
  for index, element in mod_elems {
    if element.mode is Declarative {
      instance.drop_element(index)
    }
  }
  instance
}

///|
/// Construct a Store-owned call context for an existing host function.
pub fn Store::host_call_instance(
  self : Store,
  address : Int32,
  types? : ReadOnlyArray[@types.SubType],
  type_rec_groups? : ReadOnlyArray[Int32],
  type_idx? : Int32,
) -> ModuleInstance raise RuntimeError {
  self.ensure_open()
  guard self.get_func_inst(address)
    is (HostFunc(_) | ThrowingHostFunc(_) | AsyncHostFunc(_)) else {
    raise TypeMismatch
  }
  let signature = self.get_func_type(address)
  match types {
    None => {
      let instance = {
        ..ModuleInstance(),
        types: [@types.SubType::from_func(signature)],
        canonical_type_indices: [0],
        func_addrs: [address],
        func_type_indices: [0],
      }
      self.register_instance(instance) |> ignore
      instance
    }
    Some(custom_types) => {
      let tidx = type_idx.unwrap_or(0)
      if tidx < 0 || tidx >= custom_types.length() {
        raise TypeMismatch
      }
      guard custom_types[tidx].composite is Func(expected_sig) &&
        expected_sig == signature else {
        raise TypeMismatch
      }
      let rec_groups = type_rec_groups.unwrap_or([])
      if !rec_groups.is_empty() && rec_groups.length() != custom_types.length() {
        raise TypeMismatch
      }
      let canonical = ReadOnlyArray::from_array(
        @types.compute_canonical_type_indices(
          [..custom_types],
          type_rec_groups=[..rec_groups],
        ),
      )
      let instance = {
        ..ModuleInstance(),
        types: custom_types,
        type_rec_groups: rec_groups,
        canonical_type_indices: canonical,
        func_addrs: [address],
        func_type_indices: [tidx],
      }
      let inst_idx = self.register_instance(instance)
      if address >= 0 && address < self.func_owners.length() {
        let prev_owner = self.func_owners[address]
        self.func_owners[address] = Module(inst_idx)
        self.on_instantiation_rollback(fn() {
          if address < self.func_owners.length() {
            self.func_owners[address] = prev_owner
          }
        })
      }
      if address >= 0 && address < self.func_type_indices.length() {
        let prev_tidx = self.func_type_indices[address]
        self.func_type_indices[address] = tidx
        self.on_instantiation_rollback(fn() {
          if address < self.func_type_indices.length() {
            self.func_type_indices[address] = prev_tidx
          }
        })
      }
      self.refresh_native_funcref_types(instance)
      self.check_instance(instance)
      instance
    }
  }
}

///|
/// Register a lightweight Store-owned type scope for synthesized GC types.
pub fn Store::type_carrier_instance(
  self : Store,
  types : ReadOnlyArray[@types.SubType],
  type_rec_groups? : ReadOnlyArray[Int32],
) -> ModuleInstance raise RuntimeError {
  self.ensure_open()
  let rec_groups = type_rec_groups.unwrap_or([])
  if !rec_groups.is_empty() && rec_groups.length() != types.length() {
    raise TypeMismatch
  }
  let canonical = ReadOnlyArray::from_array(
    @types.compute_canonical_type_indices(
      [..types],
      type_rec_groups=[..rec_groups],
    ),
  )
  let instance = {
    ..ModuleInstance(),
    types,
    type_rec_groups: rec_groups,
    canonical_type_indices: canonical,
  }
  self.register_instance(instance) |> ignore
  instance
}

///|
/// Publish a checked namespace of host exports in this Store.
pub fn Store::host_exports(
  self : Store,
  exports : ArrayView[(String, ExternVal)],
) -> ModuleInstance raise RuntimeError {
  self.ensure_open()
  let instance = ModuleInstance()
  let funcs : Array[Int32] = []
  let tables : Array[Int32] = []
  let memories : Array[Int32] = []
  let globals : Array[Int32] = []
  let tags : Array[Int32] = []
  let definitions : Array[@types.Export] = []
  for (name, value) in exports {
    let desc : @types.ExportDesc = match value {
      Func(address) => {
        guard self.get_func_inst(address)
          is (HostFunc(_) | ThrowingHostFunc(_) | AsyncHostFunc(_)) else {
          raise TypeMismatch
        }
        funcs.push(address)
        Func(funcs.length() - 1)
      }
      Table(address) => {
        self.get_table(address) |> ignore
        tables.push(address)
        Table(tables.length() - 1)
      }
      Memory(address) => {
        self.get_mem(address) |> ignore
        memories.push(address)
        Memory(memories.length() - 1)
      }
      Global(address) => {
        self.get_global(address) |> ignore
        globals.push(address)
        Global(globals.length() - 1)
      }
      Tag(address) => {
        self.get_tag_type(address) |> ignore
        tags.push(address)
        Tag(tags.length() - 1)
      }
    }
    definitions.push({ name, desc, })
  }
  let instance = {
    ..instance,
    func_addrs: ReadOnlyArray::from_array(funcs),
    table_addrs: ReadOnlyArray::from_array(tables),
    mem_addrs: ReadOnlyArray::from_array(memories),
    global_addrs: ReadOnlyArray::from_array(globals),
    tag_addrs: ReadOnlyArray::from_array(tags),
    exports: ReadOnlyArray::from_array(definitions),
  }
  self.register_instance(instance) |> ignore
  instance
}

///|
/// Check a guest tag's canonical function type, including its recursive group.
/// Host tags have a parameter signature but no defining type index.
pub fn Store::tag_type_matches(
  self : Store,
  address : Int32,
  target : @types.Module,
  expected : Int32,
  actual : @types.FuncType,
) -> Bool {
  let index = self.get_tag_type_idx(address)
  if index >= 0 && self.get_tag_owner(address) is Some(owner) {
    index < owner.types.length() &&
    @types.TypeEquivalenceContext::cross_module(
      owner.types,
      target.types,
      rec_groups1=owner.type_rec_groups,
      rec_groups2=target.type_rec_groups,
    ).types_equivalent(index, expected)
  } else {
    actual.params == target.validated_func_type_at(expected).params
  }
}

///|
/// Check a resource's declared value type in the exporting instance's type
/// space. Mutable resources also require the reverse relation.
pub fn Store::resource_value_type_matches(
  self : Store,
  resource : ExternVal,
  target : @types.Module,
  actual : @types.ValueType,
  expected : @types.ValueType,
  invariant~ : Bool,
) -> Bool {
  if !expected.is_reference() {
    return actual == expected
  }
  let context = self.resource_type_context(resource, target)
  context.value_type_subtype(actual, expected) &&
  (
    !invariant ||
    reverse_type_context(context).value_type_subtype(expected, actual)
  )
}

///|
fn Store::record_resource_origin(
  self : Store,
  binding : ResourceBinding?,
  instance : Int32,
) -> Unit {
  if binding is Some(binding) && binding.type_instance is None {
    binding.type_instance = Some(instance)
    self.on_instantiation_rollback(fn() { binding.type_instance = None })
  }
}

///|
fn Store::resource_type_context(
  self : Store,
  value : ExternVal,
  target : @types.Module,
) -> @types.SubtypingContext {
  let binding = match value {
    Table(address) => self.tables.get(address).bind(table => table.binding)
    Global(address) => self.globals.get(address).bind(global => global.binding)
    _ => None
  }
  let owner = binding
    .bind(binding => binding.type_instance)
    .bind(index => self.instances.get(index))
  match owner {
    Some(owner) =>
      @types.SubtypingContext::cross_module(
        owner.types,
        target.types,
        rec_groups1=owner.type_rec_groups,
        rec_groups2=target.type_rec_groups,
      )
    None =>
      @types.SubtypingContext::same_module(
        target.types,
        rec_groups=target.type_rec_groups,
      )
  }
}

///|
fn reverse_type_context(
  context : @types.SubtypingContext,
) -> @types.SubtypingContext {
  if !context.cross_module {
    return context
  }
  @types.SubtypingContext::cross_module(
    context.types2,
    context.types1,
    rec_groups1=context.rec_groups2,
    rec_groups2=context.rec_groups1,
    canonical1=context.canonical2,
    canonical2=context.canonical1,
  )
}

///|
/// Read one evaluated element without copying a segment during bulk initialization.
pub fn ModuleInstance::element_value(
  self : ModuleInstance,
  segment : Int32,
  index : Int32,
) -> @types.Value raise RuntimeError {
  self.ensure_live()
  guard segment >= 0 && segment < self.elem_values.length() else {
    raise UndefinedElement
  }
  guard self.elem_values[segment].get(index) is Some(value) else {
    raise UndefinedElement
  }
  value
}

///|
fn ModuleInstance::ensure_live(
  self : ModuleInstance,
) -> Unit raise RuntimeError {
  guard self.owner is Some(owner) else { raise InvalidHandle }
  if owner.val {
    raise StoreClosed
  }
  if self.store_idx < 0 {
    raise InvalidHandle
  }
}

///|
/// A call-scoped sink for the instance's authoritative segment drop flags.
pub(open) trait SegmentDropBinding {
  fn bind_segment_drop_flags(Self, FixedArray[Bool], FixedArray[Bool]) -> Unit
}
