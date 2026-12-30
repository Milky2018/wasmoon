///|
/// Proven local call effects. Polls can suspend or reenter the embedding.
#derive(Eq, Debug)
pub(all) enum WasmFunctionEffects {
  NonCollectingReadOnly
  NonCollectingReadWrite
  NonCollectingLinearReadOnly
  ReadOnlyExceptPolls
}

///|
pub extend WasmFunctionEffects with Eq::{equal, not_equal}

///|
pub extend WasmFunctionEffects with Debug::{to_repr}

///|
/// The lowered MilkIR carrier contract for a WebAssembly function type.
#derive(Eq, Debug)
pub(all) struct WasmFunctionContract {
  params : Array[@milkir.Type]
  results : Array[@milkir.Type]
}

///|
/// The lowered MilkIR carrier and packed representation of a WebAssembly field.
#derive(Eq, Debug)
pub(all) enum WasmStorageContract {
  Value(@milkir.Type)
  Packed8
  Packed16
}

///|
/// The contextual contract for one WebAssembly struct field or array element.
#derive(Eq, Debug)
pub(all) struct WasmFieldContract {
  storage : WasmStorageContract
  mutable_ : Bool
  defaultable : Bool
}

///|
/// The contextual contract for a WebAssembly indexed type.
#derive(Eq, Debug)
pub(all) enum WasmDefinedTypeContract {
  Function(WasmFunctionContract)
  Continuation(Int32)
  Struct(Array[WasmFieldContract])
  Array(WasmFieldContract)
}

///|
/// The contextual contract for a WebAssembly table.
#derive(Eq, Debug)
pub(all) struct WasmTableContract {
  index_type : @milkir.Type
  element_type : @milkir.Type
}

///|
/// Module and linker metadata required to validate Wasm extension operations.
///
/// The context is supplied explicitly at the Wasm adapter seam and is never
/// stored in MilkIR. Linked direct functions use their remapped global index;
/// indexed types, tables, tags, and segments use module-local indices.
struct WasmValidationContext {
  memory32_min_bytes : Int64
  single_unshared_memory : Bool
  function_contract : (Int32) -> WasmFunctionContract?
  final_types : Map[Int32, Bool]
  function_types : Map[Int32, Int32]
  function_effects : Map[Int32, WasmFunctionEffects]
  defined_type_contract : (Int32) -> WasmDefinedTypeContract?
  table_contract : (Int32) -> WasmTableContract?
  tag_contract : (Int32) -> WasmFunctionContract?
  memory_exists : (Int32) -> Bool
  global_count : Int32?
  data_segment_exists : (Int32) -> Bool
  element_segment_type : (Int32) -> @milkir.Type?
}

///|
/// Resolver interface used to construct a contextual-validation adapter.
pub(all) struct WasmValidationResolvers {
  function_contract : (Int32) -> WasmFunctionContract?
  defined_type_contract : (Int32) -> WasmDefinedTypeContract?
  table_contract : (Int32) -> WasmTableContract?
  tag_contract : (Int32) -> WasmFunctionContract?
  memory_exists : (Int32) -> Bool
  data_segment_exists : (Int32) -> Bool
  element_segment_type : (Int32) -> @milkir.Type?
}

///|
/// Construct an explicit contextual-validation adapter.
pub fn WasmValidationContext::new(
  resolvers : WasmValidationResolvers,
  final_types~ : Array[Int32] = [],
  single_unshared_memory~ : Bool = false,
  memory32_min_bytes~ : Int64 = 0L,
  function_types~ : Map[Int32, Int32] = Map([]),
  function_effects~ : Map[Int32, WasmFunctionEffects] = Map([]),
  global_count? : Int32,
) -> WasmValidationContext {
  let finality : Map[Int32, Bool] = Map([])
  for index in final_types {
    finality[index] = true
  }
  let known_effects : Map[Int32, WasmFunctionEffects] = Map([])
  for index, effects in function_effects {
    if index >= 0 && function_types.contains(index) {
      known_effects[index] = effects
    }
  }
  {
    memory32_min_bytes,
    single_unshared_memory,
    function_effects: known_effects,
    function_contract: resolvers.function_contract,
    final_types: finality,
    function_types: function_types.copy(),
    defined_type_contract: resolvers.defined_type_contract,
    table_contract: resolvers.table_contract,
    tag_contract: resolvers.tag_contract,
    memory_exists: resolvers.memory_exists,
    global_count,
    data_segment_exists: resolvers.data_segment_exists,
    element_segment_type: resolvers.element_segment_type,
  }
}

///|
/// The module has exactly one unshared linear memory.
pub fn WasmValidationContext::has_single_unshared_memory(
  self : WasmValidationContext,
) -> Bool {
  self.single_unshared_memory
}

///|
pub fn WasmValidationContext::memory32_min_bytes(
  self : WasmValidationContext,
) -> Int64 {
  self.memory32_min_bytes
}

///|
/// An embedding proof for a defined direct callee with no collection, reentry
/// or suspension. Missing proofs preserve the conservative call protocol.
pub fn WasmValidationContext::function_is_noncollecting(
  self : WasmValidationContext,
  index : Int32,
) -> Bool {
  self.function_effects.get(index)
  is Some(
    NonCollectingReadOnly
    | NonCollectingReadWrite
    | NonCollectingLinearReadOnly,
  )
}

///|
/// Linear reads are not covered by the GC-only memory epoch used for call CSE.
pub fn WasmValidationContext::preserves_linear_memory(
  self : WasmValidationContext,
  index : Int32,
  ignoring_polls~ : Bool,
) -> Bool {
  match self.function_effects.get(index) {
    Some(NonCollectingReadOnly | NonCollectingLinearReadOnly) => true
    Some(ReadOnlyExceptPolls) => ignoring_polls
    _ => false
  }
}

///|
/// Read-only proofs additionally exclude writes to globals and GC payloads.
pub fn WasmValidationContext::function_is_readonly(
  self : WasmValidationContext,
  index : Int32,
) -> Bool {
  self.function_effects.get(index) == Some(NonCollectingReadOnly)
}

///|
/// Exact module-local type identity for a linked defined function.
pub fn WasmValidationContext::function_has_type_index(
  self : WasmValidationContext,
  function_index : Int32,
  type_index : Int32,
) -> Bool {
  self.function_types.get(function_index) == Some(type_index)
}

///|
/// Check a function template's carrier signature before inlining its body.
pub fn WasmValidationContext::admits_function_body(
  self : WasmValidationContext,
  index : Int32,
  function : @milkir.Function,
) -> Bool {
  guard (self.function_contract)(index) is Some(contract) &&
    function.params.length() == contract.params.length() + 1 &&
    function.params[0].1 == I64 &&
    function.results == contract.results else {
    return false
  }
  for i, type_ in contract.params {
    if function.params[i + 1].1 != type_ {
      return false
    }
  }
  true
}

///|
/// Finality selects a compact exact-layout hit path; every miss still uses the
/// complete nominal accessor. Missing producer metadata is conservative.
pub fn WasmValidationContext::is_final_type(
  self : WasmValidationContext,
  index : Int32,
) -> Bool {
  self.final_types.contains(index)
}

///|
/// Construct a context that rejects every module-indexed operation.
///
/// This is useful for lowering functions that contain only context-free Wasm
/// operations; it is not a fallback for module-produced MilkIR.
pub fn WasmValidationContext::empty() -> WasmValidationContext {
  WasmValidationContext::new({
    function_contract: fn(_) { None },
    defined_type_contract: fn(_) { None },
    table_contract: fn(_) { None },
    tag_contract: fn(_) { None },
    memory_exists: fn(_) { false },
    data_segment_exists: fn(_) { false },
    element_segment_type: fn(_) { None },
  })
}

///|
fn WasmStorageContract::carrier(self : WasmStorageContract) -> @milkir.Type {
  match self {
    Value(ty) => ty
    Packed8 | Packed16 => I32
  }
}

///|
fn WasmStorageContract::packed_width(self : WasmStorageContract) -> Int32? {
  match self {
    Value(_) => None
    Packed8 => Some(1)
    Packed16 => Some(2)
  }
}

///|
fn WasmDefinedTypeContract::reference_carrier(
  self : WasmDefinedTypeContract,
) -> @milkir.Type {
  match self {
    Function(_) => CallableRef
    Struct(_) | Array(_) | Continuation(_) => Ref
  }
}

///|
priv suberror ContextualError {
  InvalidExtension(String, String)
}

///|
fn contextual_message(opcode : String, message : String) -> String {
  "malformed contextual Wasm MilkIR extension '\{opcode}': \{message}"
}

///|
fn types_equal(
  actual : ReadOnlyArray[@milkir.Type],
  offset : Int32,
  expected : Array[@milkir.Type],
) -> Bool {
  if actual.length() - offset != expected.length() {
    return false
  }
  for i, ty in expected {
    if actual[offset + i] != ty {
      return false
    }
  }
  true
}

///|
fn type_arrays_equal(
  left : Array[@milkir.Type],
  right : Array[@milkir.Type],
) -> Bool {
  if left.length() != right.length() {
    return false
  }
  for i, ty in left {
    if right[i] != ty {
      return false
    }
  }
  true
}

///|
fn type_array_text(types : Array[@milkir.Type]) -> String {
  "[\{types.map(fn(ty) { ty.to_string() }).join(", ")}]"
}

///|
fn actual_type_suffix_text(
  types : ReadOnlyArray[@milkir.Type],
  offset : Int32,
) -> String {
  let names : Array[String] = []
  for i in offset..<types.length() {
    names.push(types[i].to_string())
  }
  "[\{names.join(", ")}]"
}

///|
fn validate_signature(
  wire_name : String,
  view : @milkir.ExtensionInstView,
  operand_offset : Int32,
  contract : WasmFunctionContract,
  expected_results : Array[@milkir.Type],
) -> Unit raise ContextualError {
  if !types_equal(view.operand_types, operand_offset, contract.params) {
    raise InvalidExtension(
      wire_name,
      "expected call parameters \{type_array_text(contract.params)}, got \{actual_type_suffix_text(view.operand_types, operand_offset)}",
    )
  }
  if !types_equal(view.result_types, 0, expected_results) {
    raise InvalidExtension(
      wire_name,
      "expected call results \{type_array_text(expected_results)}, got \{actual_type_suffix_text(view.result_types, 0)}",
    )
  }
}

///|
fn validate_direct_call(
  wire_name : String,
  view : @milkir.ExtensionInstView,
  context : WasmValidationContext,
  function_index : Int32,
  tail_results : Array[@milkir.Type]?,
) -> Unit raise ContextualError {
  let contract = match (context.function_contract)(function_index) {
    Some(contract) => contract
    None =>
      raise InvalidExtension(
        wire_name,
        "unknown linked function index \{function_index}",
      )
  }
  let instruction_results = if tail_results is Some(_) {
    []
  } else {
    contract.results
  }
  validate_signature(wire_name, view, 0, contract, instruction_results)
  if tail_results is Some(results) &&
    !type_arrays_equal(contract.results, results) {
    raise InvalidExtension(
      wire_name,
      "target results \{type_array_text(contract.results)} do not match enclosing function results \{type_array_text(results)}",
    )
  }
}

///|
fn function_type_contract(
  wire_name : String,
  context : WasmValidationContext,
  type_index : Int32,
) -> WasmFunctionContract raise ContextualError {
  match (context.defined_type_contract)(type_index) {
    Some(Function(contract)) => contract
    Some(_) =>
      raise InvalidExtension(
        wire_name,
        "type index \{type_index} is not a function type",
      )
    None =>
      raise InvalidExtension(wire_name, "unknown type index \{type_index}")
  }
}

///|
fn validate_indirect_call(
  wire_name : String,
  view : @milkir.ExtensionInstView,
  context : WasmValidationContext,
  type_index : Int32,
  table_index : Int32?,
  tail_results : Array[@milkir.Type]?,
) -> Unit raise ContextualError {
  let contract = function_type_contract(wire_name, context, type_index)
  if table_index is Some(index) {
    let table = match (context.table_contract)(index) {
      Some(table) => table
      None => raise InvalidExtension(wire_name, "unknown table index \{index}")
    }
    if table.element_type != CallableRef {
      raise InvalidExtension(
        wire_name,
        "table index \{index} has non-callable element carrier \{table.element_type}",
      )
    }
    if view.operand_types[0] != table.index_type {
      raise InvalidExtension(
        wire_name,
        "table index \{index} expects element index \{table.index_type}, got \{view.operand_types[0]}",
      )
    }
  }
  let instruction_results = if tail_results is Some(_) {
    []
  } else {
    contract.results
  }
  validate_signature(wire_name, view, 1, contract, instruction_results)
  if tail_results is Some(results) &&
    !type_arrays_equal(contract.results, results) {
    raise InvalidExtension(
      wire_name,
      "target results \{type_array_text(contract.results)} do not match enclosing function results \{type_array_text(results)}",
    )
  }
}

///|
fn struct_fields(
  wire_name : String,
  context : WasmValidationContext,
  type_index : Int32,
) -> Array[WasmFieldContract] raise ContextualError {
  match (context.defined_type_contract)(type_index) {
    Some(Struct(fields)) => fields
    Some(_) =>
      raise InvalidExtension(
        wire_name,
        "type index \{type_index} is not a struct type",
      )
    None =>
      raise InvalidExtension(wire_name, "unknown type index \{type_index}")
  }
}

///|
fn struct_field(
  wire_name : String,
  context : WasmValidationContext,
  type_index : Int32,
  field_index : Int32,
) -> WasmFieldContract raise ContextualError {
  let fields = struct_fields(wire_name, context, type_index)
  match fields.get(field_index) {
    Some(field) => field
    None =>
      raise InvalidExtension(
        wire_name,
        "unknown field index \{field_index} for struct type \{type_index}",
      )
  }
}

///|
fn array_element(
  wire_name : String,
  context : WasmValidationContext,
  type_index : Int32,
) -> WasmFieldContract raise ContextualError {
  match (context.defined_type_contract)(type_index) {
    Some(Array(element)) => element
    Some(_) =>
      raise InvalidExtension(
        wire_name,
        "type index \{type_index} is not an array type",
      )
    None =>
      raise InvalidExtension(wire_name, "unknown type index \{type_index}")
  }
}

///|
fn validate_struct_new(
  wire_name : String,
  view : @milkir.ExtensionInstView,
  context : WasmValidationContext,
  type_index : Int32,
  use_default : Bool,
) -> Unit raise ContextualError {
  let fields = struct_fields(wire_name, context, type_index)
  if use_default {
    for field in fields {
      if !field.defaultable {
        raise InvalidExtension(
          wire_name,
          "struct type \{type_index} contains a non-defaultable field",
        )
      }
    }
    return
  }
  let expected = fields.map(fn(field) { field.storage.carrier() })
  if !types_equal(view.operand_types, 0, expected) {
    raise InvalidExtension(
      wire_name,
      "expected fields \{type_array_text(expected)}, got \{actual_type_suffix_text(view.operand_types, 0)}",
    )
  }
}

///|
fn validate_struct_get(
  wire_name : String,
  view : @milkir.ExtensionInstView,
  context : WasmValidationContext,
  type_index : Int32,
  field_index : Int32,
  packed_width : Int32?,
) -> Unit raise ContextualError {
  let field = struct_field(wire_name, context, type_index, field_index)
  if field.storage.packed_width() != packed_width {
    raise InvalidExtension(
      wire_name,
      "field \{field_index} of struct type \{type_index} has packed width \{Repr(field.storage.packed_width())}, got \{Repr(packed_width)}",
    )
  }
  let expected = field.storage.carrier()
  if view.result_types[0] != expected {
    raise InvalidExtension(
      wire_name,
      "field \{field_index} of struct type \{type_index} has carrier \{expected}, got \{view.result_types[0]}",
    )
  }
}

///|
fn validate_struct_set(
  wire_name : String,
  view : @milkir.ExtensionInstView,
  context : WasmValidationContext,
  type_index : Int32,
  field_index : Int32,
) -> Unit raise ContextualError {
  let field = struct_field(wire_name, context, type_index, field_index)
  if !field.mutable_ {
    raise InvalidExtension(
      wire_name,
      "field \{field_index} of struct type \{type_index} is immutable",
    )
  }
  let expected = field.storage.carrier()
  if view.operand_types[1] != expected {
    raise InvalidExtension(
      wire_name,
      "field \{field_index} of struct type \{type_index} has carrier \{expected}, got \{view.operand_types[1]}",
    )
  }
}

///|
fn validate_array_new(
  wire_name : String,
  view : @milkir.ExtensionInstView,
  context : WasmValidationContext,
  type_index : Int32,
  use_default : Bool,
  fixed_count : Int32?,
) -> Unit raise ContextualError {
  let element = array_element(wire_name, context, type_index)
  if use_default {
    if !element.defaultable {
      raise InvalidExtension(
        wire_name,
        "array type \{type_index} has a non-defaultable element",
      )
    }
    return
  }
  let value_count = fixed_count.unwrap_or(1)
  let value_offset = 0
  for i in 0..<value_count {
    if view.operand_types[value_offset + i] != element.storage.carrier() {
      raise InvalidExtension(
        wire_name,
        "array type \{type_index} expects element carrier \{element.storage.carrier()}, got \{view.operand_types[value_offset + i]}",
      )
    }
  }
}

///|
fn validate_array_get(
  wire_name : String,
  view : @milkir.ExtensionInstView,
  context : WasmValidationContext,
  type_index : Int32,
  packed_width : Int32?,
) -> Unit raise ContextualError {
  let element = array_element(wire_name, context, type_index)
  if element.storage.packed_width() != packed_width {
    raise InvalidExtension(
      wire_name,
      "array type \{type_index} has packed width \{Repr(element.storage.packed_width())}, got \{Repr(packed_width)}",
    )
  }
  let expected = element.storage.carrier()
  if view.result_types[0] != expected {
    raise InvalidExtension(
      wire_name,
      "array type \{type_index} has element carrier \{expected}, got \{view.result_types[0]}",
    )
  }
}

///|
fn validate_mutable_array_value(
  wire_name : String,
  view : @milkir.ExtensionInstView,
  context : WasmValidationContext,
  type_index : Int32,
  value_index : Int32,
) -> Unit raise ContextualError {
  let element = array_element(wire_name, context, type_index)
  if !element.mutable_ {
    raise InvalidExtension(wire_name, "array type \{type_index} is immutable")
  }
  let expected = element.storage.carrier()
  if view.operand_types[value_index] != expected {
    raise InvalidExtension(
      wire_name,
      "array type \{type_index} has element carrier \{expected}, got \{view.operand_types[value_index]}",
    )
  }
}

///|
fn validate_array_copy(
  wire_name : String,
  context : WasmValidationContext,
  destination_type : Int32,
  source_type : Int32,
) -> Unit raise ContextualError {
  let destination = array_element(wire_name, context, destination_type)
  let source = array_element(wire_name, context, source_type)
  if !destination.mutable_ {
    raise InvalidExtension(
      wire_name,
      "destination array type \{destination_type} is immutable",
    )
  }
  if destination.storage != source.storage {
    raise InvalidExtension(
      wire_name,
      "array element storage mismatch between destination type \{destination_type} and source type \{source_type}",
    )
  }
}

///|
fn data_compatible(storage : WasmStorageContract) -> Bool {
  match storage {
    Packed8 | Packed16 | Value(I32 | I64 | F32 | F64 | V128) => true
    _ => false
  }
}

///|
fn validate_array_segment(
  wire_name : String,
  context : WasmValidationContext,
  type_index : Int32,
  segment_index : Int32,
  data_segment~ : Bool,
  require_mutable~ : Bool,
) -> Unit raise ContextualError {
  let element = array_element(wire_name, context, type_index)
  if require_mutable && !element.mutable_ {
    raise InvalidExtension(wire_name, "array type \{type_index} is immutable")
  }
  if data_segment {
    if !(context.data_segment_exists)(segment_index) {
      raise InvalidExtension(
        wire_name,
        "unknown data segment index \{segment_index}",
      )
    }
    if !data_compatible(element.storage) {
      raise InvalidExtension(
        wire_name,
        "array type \{type_index} is not compatible with a data segment",
      )
    }
  } else {
    let segment_type = match (context.element_segment_type)(segment_index) {
      Some(ty) => ty
      None =>
        raise InvalidExtension(
          wire_name,
          "unknown element segment index \{segment_index}",
        )
    }
    if segment_type != element.storage.carrier() {
      raise InvalidExtension(
        wire_name,
        "element segment \{segment_index} has carrier \{segment_type}, expected \{element.storage.carrier()}",
      )
    }
  }
}

///|
fn validate_reference_type(
  wire_name : String,
  view : @milkir.ExtensionInstView,
  context : WasmValidationContext,
  type_index : Int32,
  check_result : Bool,
) -> Unit raise ContextualError {
  let carrier : @milkir.Type = if type_index < 0 {
    match type_index {
      -1 | -2 | -3 | -4 | -5 | -8 => Ref
      -6 | -9 => CallableRef
      -7 | -10 => OpaqueRef
      _ =>
        raise InvalidExtension(wire_name, "unknown heap type id \{type_index}")
    }
  } else {
    match (context.defined_type_contract)(type_index) {
      Some(contract) => contract.reference_carrier()
      None =>
        raise InvalidExtension(wire_name, "unknown type index \{type_index}")
    }
  }
  if check_result && view.result_types[0] != carrier {
    raise InvalidExtension(
      wire_name,
      "type index \{type_index} has reference carrier \{carrier}, got \{view.result_types[0]}",
    )
  }
}

///|
fn validate_throw(
  wire_name : String,
  view : @milkir.ExtensionInstView,
  context : WasmValidationContext,
  tag_index : Int32,
) -> Unit raise ContextualError {
  let contract = match (context.tag_contract)(tag_index) {
    Some(contract) => contract
    None => raise InvalidExtension(wire_name, "unknown tag index \{tag_index}")
  }
  if contract.results.length() != 0 {
    raise InvalidExtension(
      wire_name,
      "tag index \{tag_index} has a non-empty result contract",
    )
  }
  if !types_equal(view.operand_types, 0, contract.params) {
    raise InvalidExtension(
      wire_name,
      "tag index \{tag_index} expects values \{type_array_text(contract.params)}, got \{actual_type_suffix_text(view.operand_types, 0)}",
    )
  }
}

///|
/// Validate one Wasm extension against module and linker metadata.
pub fn WasmValidationContext::validate_extension(
  self : WasmValidationContext,
  view : @milkir.ExtensionInstView,
  enclosing_results : Array[@milkir.Type],
) -> String? {
  if validate_extension(view) is Some(message) {
    return Some(message)
  }
  let opcode = match decode(view.op) {
    Some(opcode) => opcode
    None => return Some("invalid Wasm extension after local validation")
  }
  self.check_opcode(opcode, view, enclosing_results) catch {
    InvalidExtension(opcode, message) =>
      return Some(contextual_message(opcode, message))
  }
  None
}

///|
fn WasmValidationContext::check_opcode(
  self : WasmValidationContext,
  opcode : WasmOpcode,
  view : @milkir.ExtensionInstView,
  enclosing_results : Array[@milkir.Type],
) -> Unit raise ContextualError {
  match opcode {
    WasmCall(function_index) =>
      validate_direct_call("call", view, self, function_index, None)
    ReturnCall(function_index) =>
      validate_direct_call(
        "return_call",
        view,
        self,
        function_index,
        Some(enclosing_results),
      )
    WasmCallIndirect(type_index, table_index) =>
      validate_indirect_call(
        "call_indirect",
        view,
        self,
        type_index,
        Some(table_index),
        None,
      )
    ReturnCallIndirect(type_index, table_index) =>
      validate_indirect_call(
        "return_call_indirect",
        view,
        self,
        type_index,
        Some(table_index),
        Some(enclosing_results),
      )
    CallRef(type_index) =>
      validate_indirect_call("call_ref", view, self, type_index, None, None)
    ReturnCallRef(type_index) =>
      validate_indirect_call(
        "return_call_ref",
        view,
        self,
        type_index,
        None,
        Some(enclosing_results),
      )
    GetFuncRef(function_index) =>
      if (self.function_contract)(function_index) is None {
        raise InvalidExtension(
          "get_func_ref",
          "unknown linked function index \{function_index}",
        )
      }
    ExecutableFuncRefEq(index) =>
      if (self.function_contract)(index) is None {
        raise InvalidExtension(
          "executable_funcref_eq",
          "unknown linked function index \{index}",
        )
      }
    StructNew(type_index) =>
      validate_struct_new("struct_new", view, self, type_index, false)
    StructNewDefault(type_index) =>
      validate_struct_new("struct_new_default", view, self, type_index, true)
    StructGet(type_index, field_index) =>
      validate_struct_get(
        "struct_get",
        view,
        self,
        type_index,
        field_index,
        None,
      )
    StructGetS(type_index, field_index, width) =>
      validate_struct_get(
        "struct_get_s",
        view,
        self,
        type_index,
        field_index,
        Some(width),
      )
    StructGetU(type_index, field_index, width) =>
      validate_struct_get(
        "struct_get_u",
        view,
        self,
        type_index,
        field_index,
        Some(width),
      )
    StructSet(type_index, field_index) =>
      validate_struct_set("struct_set", view, self, type_index, field_index)
    ArrayNew(type_index) =>
      validate_array_new("array_new", view, self, type_index, false, None)
    ArrayNewDefault(type_index) =>
      validate_array_new(
        "array_new_default",
        view,
        self,
        type_index,
        true,
        None,
      )
    ArrayNewFixed(type_index, count) =>
      validate_array_new(
        "array_new_fixed",
        view,
        self,
        type_index,
        false,
        Some(count),
      )
    ArrayGet(type_index) =>
      validate_array_get("array_get", view, self, type_index, None)
    ArrayGetS(type_index, width) =>
      validate_array_get("array_get_s", view, self, type_index, Some(width))
    ArrayGetU(type_index, width) =>
      validate_array_get("array_get_u", view, self, type_index, Some(width))
    ArraySet(type_index) =>
      validate_mutable_array_value("array_set", view, self, type_index, 2)
    ArrayFill(type_index) =>
      validate_mutable_array_value("array_fill", view, self, type_index, 2)
    ArrayCopy(destination_type, source_type) =>
      validate_array_copy("array_copy", self, destination_type, source_type)
    ArrayNewData(type_index, data_index) =>
      validate_array_segment(
        "array_new_data",
        self,
        type_index,
        data_index,
        data_segment=true,
        require_mutable=false,
      )
    ArrayNewElem(type_index, element_index) =>
      validate_array_segment(
        "array_new_elem",
        self,
        type_index,
        element_index,
        data_segment=false,
        require_mutable=false,
      )
    ArrayInitData(type_index, data_index) =>
      validate_array_segment(
        "array_init_data",
        self,
        type_index,
        data_index,
        data_segment=true,
        require_mutable=true,
      )
    ArrayInitElem(type_index, element_index) =>
      validate_array_segment(
        "array_init_elem",
        self,
        type_index,
        element_index,
        data_segment=false,
        require_mutable=true,
      )
    RefTest(type_index, _) =>
      validate_reference_type("ref_test", view, self, type_index, false)
    RefCast(type_index, _) =>
      validate_reference_type("ref_cast", view, self, type_index, true)
    Throw(tag_index) => validate_throw("throw", view, self, tag_index)
    _ => ()
  }
}

///|
pub fn WasmValidationContext::validate_global_value(
  self : WasmValidationContext,
  data : @milkir.GlobalValueData,
) -> String? {
  if validate_global_value(data) is Some(message) {
    return Some(message)
  }
  match data {
    ContextField(field, _, _) =>
      match decode_context_field(field) {
        Some(MemoryBase(memory_index)) =>
          if (self.memory_exists)(memory_index) {
            None
          } else {
            Some(
              contextual_message(
                "memory_base",
                "unknown memory index \{memory_index}",
              ),
            )
          }
        Some(GlobalCell(global_index)) =>
          match self.global_count {
            None => None
            Some(count) if global_index >= 0 && global_index < count => None
            Some(_) =>
              Some(
                contextual_message(
                  "global_cell",
                  "unknown global index \{global_index}",
                ),
              )
          }
        None => Some("invalid Wasm context field after local validation")
      }
  }
}

///|
/// Verify core MilkIR, local Wasm schema, and module-contextual contracts.
pub fn verify_function_with_context(
  func : @milkir.Function,
  context : WasmValidationContext,
) -> Unit raise @milkir.VerifyError {
  func.verify()
  verify_wasm_dialect(func, context)
}

///|
/// Check Wasm contracts after structural verification of an unchanged body.
pub fn verify_wasm_dialect(
  func : @milkir.Function,
  context : WasmValidationContext,
) -> Unit raise @milkir.VerifyError {
  fn validate(view : @milkir.ExtensionInstView) -> String? {
    context.validate_extension(view, func.results)
  }
  fn validate_global(data : @milkir.GlobalValueData) -> String? {
    context.validate_global_value(data)
  }
  func.verify_dialect(WASM_DIALECT, validate, validate_global)
}

///|
/// Resolve an array storage contract after contextual instruction validation.
pub fn WasmValidationContext::array_element(
  self : WasmValidationContext,
  index : Int32,
) -> WasmFieldContract? {
  match (self.defined_type_contract)(index) {
    Some(Array(field)) => Some(field)
    _ => None
  }
}

///|
/// Resolve the struct once for callers that need to inspect a field prefix.
/// The view exposes storage contracts without exposing the mutable array.
pub fn WasmValidationContext::struct_fields(
  self : WasmValidationContext,
  index : Int32,
) -> ArrayView[WasmFieldContract]? {
  match (self.defined_type_contract)(index) {
    Some(Struct(fields)) => Some(fields[:])
    _ => None
  }
}

///|
/// Resolve the semantic field contract without assuming a physical layout.
pub fn WasmValidationContext::struct_field(
  self : WasmValidationContext,
  index : Int32,
  field : Int32,
) -> WasmFieldContract? {
  match (self.defined_type_contract)(index) {
    Some(Struct(fields)) => fields.get(field)
    _ => None
  }
}
