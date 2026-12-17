// MilkIR intermediate representation.
// Based on SSA (Static Single Assignment) form

///|

///|
/// Stable index into a function's instruction arena.
pub type InstId = Int32

///|
priv struct FunctionOwnerContext {
  mut construction_error : VerifyError?
  mut deleted_instructions : Array[Bool]?
}

///|
/// The authoritative SSA definition for a value. Instruction placement is
/// deliberately absent: definitions belong to the DFG while placement belongs
/// to block layout.
#valtype
#derive(Eq)
priv enum ValueDefinition {
  Undefined
  FunctionParameter(Int32)
  BlockParameter(Int32, Int32)
  InstructionResult(InstId, Int32)
}

///|
#valtype
priv struct ValueData {
  ty : Type
  definition : ValueDefinition
}

///|
fn FunctionOwnerContext::FunctionOwnerContext() -> FunctionOwnerContext {
  { construction_error: None, deleted_instructions: None, }
}

///|
fn FunctionOwnerContext::mark_instruction_deleted(
  self : FunctionOwnerContext,
  inst_id : InstId,
) -> Unit {
  if inst_id < 0 {
    return
  }
  let deleted = match self.deleted_instructions {
    Some(bits) => bits
    None => {
      let bits : Array[Bool] = []
      self.deleted_instructions = Some(bits)
      bits
    }
  }
  while deleted.length() <= inst_id {
    deleted.push(false)
  }
  deleted[inst_id] = true
}

///|
fn FunctionOwnerContext::instruction_is_deleted(
  self : FunctionOwnerContext,
  inst_id : InstId,
) -> Bool {
  match self.deleted_instructions {
    Some(bits) => inst_id >= 0 && inst_id < bits.length() && bits[inst_id]
    None => false
  }
}

///|
fn FunctionOwnerContext::record_construction_error(
  self : FunctionOwnerContext,
  error : VerifyError,
) -> Unit {
  if self.construction_error is None {
    self.construction_error = Some(error)
  }
}

///|
fn FunctionOwnerContext::record_foreign_value(
  self : FunctionOwnerContext,
  value_id : Int32,
) -> Unit {
  self.record_construction_error(ForeignValue(value_id~))
}

///|
fn reject_foreign_value(
  owner : Ref[FunctionOwnerContext],
  value : Value,
) -> Bool {
  if !physical_equal(owner, value.owner) {
    owner.val.record_foreign_value(value.id)
    return true
  }
  false
}

///|
fn reject_foreign_values(
  owner : Ref[FunctionOwnerContext],
  values : Array[Value],
) -> Bool {
  for i in 0..<values.length() {
    let value = values[i]
    if !physical_equal(owner, value.owner) {
      owner.val.record_foreign_value(value.id)
      return true
    }
  }
  false
}

///|
fn reject_foreign_terminator_values(
  owner : Ref[FunctionOwnerContext],
  term : Terminator,
) -> Bool {
  match term {
    Jump(_, values) | Return(values) => reject_foreign_values(owner, values)
    Branch(cond, _, true_args, _, false_args) =>
      reject_foreign_value(owner, cond) ||
      reject_foreign_values(owner, true_args) ||
      reject_foreign_values(owner, false_args)
    Brz(cond, _, _) | Brnz(cond, _, _) | BrTable(cond, _, _) =>
      reject_foreign_value(owner, cond)
    Trap(_, _) | TrapExit(_) => false
  }
}

///|
/// IR Value - represents a virtual register in SSA form
/// Each value is defined exactly once and can be used multiple times
pub struct Value {
  priv owner : Ref[FunctionOwnerContext]
  id : Int32 // Unique identifier within a function
  ty : Type // The type of this value
}

///|
fn Value::Value(
  owner : Ref[FunctionOwnerContext],
  id : Int32,
  ty : Type,
) -> Value {
  { owner, id, ty, }
}

///|
pub impl Eq for Value with fn equal(self, other) {
  physical_equal(self.owner, other.owner) &&
  self.id == other.id &&
  self.ty == other.ty
}

///|
pub impl Hash for Value with fn hash_combine(self, hasher) {
  // Owner identity deliberately does not contribute to the hash. Values from
  // different functions may collide, but equal values always hash equally.
  hasher.combine(self.id)
  hasher.combine(self.ty)
}

///|
pub impl Debug for Value with fn to_repr(self) {
  Repr::record({ "id": Repr(self.id), "ty": Repr(self.ty) })
}

///|
/// IR type system for scalar, vector, pointer, and reference-typed values.
///
/// `Ptr`, `Ref`, `CallableRef`, and `OpaqueRef` are fixed-width 64-bit
/// carriers. Their representation does not vary with the host pointer width.
#derive(Debug, Eq, Hash)
pub(all) enum Type {
  I32
  I64
  F32
  F64
  V128 // SIMD 128-bit vector
  Ptr
  Ref
  CallableRef
  OpaqueRef
}

///|
/// Keep `Show` behavior while migrating from deprecated `derive(Show)` to
/// `derive(Debug)`.
pub impl Show for Type with fn output(self, logger) {
  logger.write_string(
    match self {
      I32 => "i32"
      I64 => "i64"
      F32 => "f32"
      F64 => "f64"
      V128 => "v128"
      Ptr => "ptr"
      Ref => "ref"
      CallableRef => "callable_ref"
      OpaqueRef => "opaque_ref"
    },
  )
}

///|
#derive(Eq, Debug, Hash)
pub struct Signature {
  params : Array[Type]
  results : Array[Type]
}

///|
pub fn Signature::Signature(
  params : Array[Type],
  results : Array[Type],
) -> Signature {
  { params, results, }
}

///|
#derive(Eq, Debug, Hash)
pub struct ExternalSymbol {
  name : String
}

///|
/// Opaque embedding-context field identity.
///
/// The dialect owns the meaning of `key` and `parameters`; MilkIR only relies
/// on the declared type and optimizer-visible global-value contract.
#derive(Eq, Debug)
pub struct ContextField {
  dialect : String
  key : Int32
  parameters : FixedArray[Int32]
  ty : Type
}

///|
pub fn ContextField::ContextField(
  dialect : String,
  key : Int32,
  parameters : FixedArray[Int32],
  ty : Type,
) -> ContextField {
  { dialect, key, parameters, ty, }
}

///|
pub impl Hash for ContextField with fn hash_combine(self, hasher) {
  hasher.combine(self.dialect)
  hasher.combine(self.key)
  hasher.combine(self.ty)
  hasher.combine(self.parameters.length())
  for parameter in self.parameters {
    hasher.combine(parameter)
  }
}

///|
/// Disjoint abstract memory regions used by alias analysis.
#derive(Debug, Eq, Hash)
pub(all) enum AliasRegion {
  Heap(Int32)
  Table(Int32)
  Context
  Control
  Other
}

///|
/// Whether a context field may change while the function is executing.
///
/// `Stable` grants reuse permission for one invocation. `Mutable` requires
/// invalidation at calls and writes that may affect the context region.
#derive(Debug, Eq, Hash)
pub(all) enum GlobalValueStability {
  Stable
  Mutable
}

///|
/// Function-scoped global-value declaration.
#derive(Debug, Eq, Hash)
pub(all) enum GlobalValueData {
  ContextField(ContextField, GlobalValueStability, AliasRegion)
}

///|
pub fn GlobalValueData::context_field(
  field : ContextField,
  stability : GlobalValueStability,
  result_region : AliasRegion,
) -> GlobalValueData {
  ContextField(field, stability, result_region)
}

///|
fn GlobalValueData::result_type(self : GlobalValueData) -> Type {
  match self {
    ContextField(field, _, _) => field.ty
  }
}

///|
/// Function-owned handle to an interned global-value declaration.
pub struct GlobalValue {
  priv owner : Ref[FunctionOwnerContext]
  id : Int32
}

///|
fn GlobalValue::GlobalValue(
  owner : Ref[FunctionOwnerContext],
  id : Int32,
) -> GlobalValue {
  { owner, id, }
}

///|
pub impl Eq for GlobalValue with fn equal(self, other) {
  physical_equal(self.owner, other.owner) && self.id == other.id
}

///|
pub impl Hash for GlobalValue with fn hash_combine(self, hasher) {
  hasher.combine(self.id)
}

///|
pub impl Debug for GlobalValue with fn to_repr(self) {
  Repr::record({ "id": Repr(self.id) })
}

///|
pub fn ExternalSymbol::ExternalSymbol(name : String) -> ExternalSymbol {
  { name, }
}

///|
/// The dialect validator owns these claims. Missing contracts are unknown,
/// including memory writes and traps. `Other` writes invalidate every region.
/// Pointer provenance describes the projected payload, not the metadata read
/// needed to produce its address.
#derive(Eq, Hash, Debug)
pub(all) struct ExtensionEffects {
  read : AliasRegion?
  write : AliasRegion?
  may_trap : Bool
  observable : Bool
  // A physical-address epoch is independent of logical alias-region writes.
  // Address-producing extensions (pointer_region != None) and raw loads
  // depend on this epoch. Invalidating it never permits retaining a borrow.
  invalidates_addresses : Bool
  pointer_region : AliasRegion?
  // A dialect-validated readable bound, valid only in the current memory
  // epoch. Zero provides no nontrapping-load guarantee.
  pointer_bytes : Int32
}

///|
pub extend ExtensionEffects with Eq::{equal, not_equal}

///|
pub extend ExtensionEffects with Hash::{hash, hash_combine}

///|
pub extend ExtensionEffects with Debug::{to_repr}

///|
#derive(Eq)
pub struct ExtOp {
  dialect : String
  opcode : String
  immediates : FixedArray[Int32]
  effects : ExtensionEffects?
  // Reusing this result also requires an unchanged physical-address epoch.
  reads_address_epoch : Bool
}

///|
pub impl Debug for ExtOp with fn to_repr(self) {
  let fields = {
    "dialect": Repr(self.dialect),
    "opcode": Repr(self.opcode),
    "immediates": Repr(self.immediates),
  }
  if self.effects is Some(effects) {
    fields["effects"] = Repr(effects)
  }
  if self.reads_address_epoch {
    fields["reads_address_epoch"] = Repr(true)
  }
  Repr::record(fields)
}

///|
#derive(Eq, Debug, Hash)
pub(all) struct ExtOpDescriptor {
  dialect : String
  opcode : String
  min_immediates : Int32
  max_immediates : Int32
}

///|
pub fn ExtOpDescriptor::ExtOpDescriptor(
  dialect : String,
  opcode : String,
  immediate_count : Int32,
) -> ExtOpDescriptor {
  {
    dialect,
    opcode,
    min_immediates: immediate_count,
    max_immediates: immediate_count,
  }
}

///|
pub fn ExtOpDescriptor::with_immediate_range(
  dialect : String,
  opcode : String,
  min_immediates : Int32,
  max_immediates : Int32,
) -> ExtOpDescriptor {
  { dialect, opcode, min_immediates, max_immediates, }
}

///|
pub fn ExtOpDescriptor::accepts_immediate_count(
  self : ExtOpDescriptor,
  count : Int32,
) -> Bool {
  count >= self.min_immediates && count <= self.max_immediates
}

///|
pub fn ExtOpDescriptor::expected_immediate_count(
  self : ExtOpDescriptor,
) -> String {
  if self.min_immediates == self.max_immediates {
    "\{self.min_immediates}"
  } else {
    "\{self.min_immediates}..\{self.max_immediates}"
  }
}

///|
pub fn ExtOp::ExtOp(
  dialect : String,
  opcode : String,
  immediates : FixedArray[Int32],
  effects~ : ExtensionEffects? = None,
  reads_address_epoch~ : Bool = false,
) -> ExtOp {
  { dialect, opcode, immediates, effects, reads_address_epoch, }
}

///|
/// Read-only instruction shape exposed to an extension dialect validator.
#derive(Debug)
pub struct ExtensionInstView {
  op : ExtOp
  operand_types : ReadOnlyArray[Type]
  result_types : ReadOnlyArray[Type]
}

///|
/// Preserve the operand/result shape when a layered dialect validates a
/// compiler-owned refinement through its semantic parent.
pub fn ExtensionInstView::with_op(
  self : ExtensionInstView,
  op : ExtOp,
) -> ExtensionInstView {
  { op, operand_types: self.operand_types, result_types: self.result_types, }
}

///|
pub fn ExtOp::matches_descriptor(
  self : ExtOp,
  descriptor : ExtOpDescriptor,
) -> Bool {
  self.dialect == descriptor.dialect &&
  self.opcode == descriptor.opcode &&
  descriptor.accepts_immediate_count(self.immediates.length())
}

///|
pub impl Hash for ExtOp with fn hash_combine(self, hasher) {
  hasher.combine(self.dialect)
  hasher.combine(self.effects)
  hasher.combine(self.reads_address_epoch)
  hasher.combine(self.opcode)
  hasher.combine(self.immediates.length())
  for imm in self.immediates {
    hasher.combine(imm)
  }
}

///|
#derive(Eq, Debug)
pub(all) enum Metadata {
  SourceLoc(String)
  SourceByteOffset(Int64)
  InlinedFunction(Int32, Int64?) // Logical callee and original instruction offset.
  NonTrappingUnshared // Proven ordinary access, eligible for adjacent pairing.
  Comment(String)
}

///|
/// Block - represents a basic block in the control flow graph
/// A basic block is a sequence of instructions with:
/// - One entry point (the first instruction)
/// - One exit point (the last instruction, a terminator)
///
/// Parameters and the terminator are exposed for zero-copy inspection. The
/// instruction layout is private because it stores arena IDs rather than
/// instruction data. Use `Block::instruction_count` and
/// `Function::block_instruction_at` to inspect it.
pub struct Block {
  priv owner : Ref[FunctionOwnerContext]
  id : Int32 // Unique block identifier
  params : Array[(Value, Type)] // Block parameters (for phi nodes)
  priv mut instructions : Array[InstId] // Stable instruction arena IDs
  mut terminator : Terminator? // How this block ends
  priv mut source_metadata : ReadOnlyArray[Metadata]
}

///|
pub impl Debug for Block with fn to_repr(self) {
  Repr::record({
    "id": Repr(self.id),
    "params": Repr(self.params),
    "instructions": Repr(self.instructions),
    "terminator": Repr(self.terminator),
  })
}

///|
fn Block::Block(owner : Ref[FunctionOwnerContext], id : Int32) -> Block {
  {
    owner,
    id,
    params: [],
    instructions: [],
    terminator: None,
    source_metadata: [],
  }
}

///|
/// Add a parameter to this block (for SSA phi nodes)
fn Block::add_param(self : Block, value : Value, ty : Type) -> Unit {
  if reject_foreign_value(self.owner, value) {
    return
  }
  self.params.push((value, ty))
}

///|
fn Block::accepts_inst(self : Block, inst : Inst) -> Bool {
  if !physical_equal(self.owner, inst.owner) {
    self.owner.val.record_construction_error(
      ForeignInstruction(inst_id=inst.id),
    )
    return false
  }
  if reject_foreign_values(self.owner, inst.args) ||
    (
      !physical_equal(inst.args, inst.operands) &&
      reject_foreign_values(self.owner, inst.operands)
    ) ||
    reject_foreign_values(self.owner, inst.results) ||
    reject_foreign_opcode_entities(self.owner, inst.opcode) {
    return false
  }
  true
}

///|
/// Add an instruction to this block
fn Block::add_inst(self : Block, inst : Inst) -> Unit {
  if !self.accepts_inst(inst) {
    return
  }
  self.instructions.push(inst.id)
}

///|
/// Detach an instruction for relocation without marking it deleted.
pub fn Block::take_inst_at(self : Block, index : Int32) -> Int32? {
  if index < 0 || index >= self.instructions.length() {
    return None
  }
  let inst_id = self.instructions[index]
  self.instructions.remove(index) |> ignore
  Some(inst_id)
}

///|
/// Replace the layout with same-function instructions without deleting them.
/// Omitted instructions must be relocated or explicitly discarded. Verification
/// rejects missing or duplicate placements; layout length never implies deletion.
pub fn Block::set_instructions(
  self : Block,
  instructions : Array[Inst],
) -> Unit {
  for inst in instructions {
    if !self.accepts_inst(inst) {
      return
    }
  }
  self.instructions = instructions.map(inst => inst.id)
}

///|
/// Remove instructions rejected by a stable predicate and mark them deleted.
pub fn Block::retain_instruction_ids(
  self : Block,
  keep : (Int32) -> Bool,
) -> Unit {
  for inst_id in self.instructions {
    if !keep(inst_id) {
      self.owner.val.mark_instruction_deleted(inst_id)
    }
  }
  self.instructions.retain(keep)
}

///|
/// Detach the complete layout for relocation without deleting instructions.
pub fn Block::clear_instructions_for_move(self : Block) -> Unit {
  self.instructions.clear()
}

///|
pub fn Block::append_inst(self : Block, inst : Inst) -> Unit {
  self.add_inst(inst)
}

///|
/// Return the number of instructions placed in this block.
pub fn Block::instruction_count(self : Block) -> Int32 {
  self.instructions.length()
}

///|
/// Borrow the stable instruction IDs. Do not retain the view across a layout
/// mutation; the backing layout cannot be mutated through this view.
pub fn Block::instruction_ids(self : Block) -> ArrayView[InstId] {
  self.instructions[:]
}

///|
/// Set the terminator for this block
#owned(metadata)
pub fn Block::set_terminator(
  self : Block,
  term : Terminator,
  metadata~ : Array[Metadata] = [],
) -> Unit {
  if reject_foreign_terminator_values(self.owner, term) {
    return
  }
  self.terminator = Some(term)
  self.source_metadata = ReadOnlyArray::from_array(metadata)
}

///|
/// Provenance is replaced explicitly with the terminator. Synthesized
/// replacements default to unknown; transformations must preserve it explicitly.
pub fn Block::terminator_metadata(self : Block) -> Array[Metadata] {
  self.source_metadata[:].to_owned()
}

///|
/// Instruction - an SSA instruction that produces a value.
///
/// Result identities are fixed by the Function DFG. Transformations may update
/// the shared `args`/`operands` array in place using same-function values, but
/// must preserve opcode arity and type contracts. Use `set_opcode` to change
/// the operation and `add_metadata` to attach metadata; do not mutate results.
/// Construct instructions through `FunctionBuilder` or `Function::new_inst`.
pub struct Inst {
  priv owner : Ref[FunctionOwnerContext]
  id : InstId
  results : Array[Value] // Values produced (empty for void instructions)
  mut opcode : Opcode // The operation
  args : Array[Value] // Generic MilkIR spelling for operands.
  operands : Array[Value] // Input values
  metadata : Array[Metadata]
}

///|
pub impl Debug for Inst with fn to_repr(self) {
  Repr::record({
    "id": Repr(self.id),
    "results": Repr(self.results),
    "opcode": Repr(self.opcode),
    "args": Repr(self.args),
    "operands": Repr(self.operands),
    "metadata": Repr(self.metadata),
  })
}

///|
/// Hash for CSE/GVN - based on opcode, result types, and operand IDs.
/// Result IDs are definitions rather than part of expression identity.
pub impl Hash for Inst with fn hash_combine(self, hasher) {
  hash_opcode_identity(self.opcode, hasher)
  hasher.combine(self.results.length())
  for result in self.results {
    hasher.combine(result.ty)
  }
  for op in self.operands {
    hasher.combine(op.id)
  }
}

///|
/// Eq for CSE/GVN - result types are part of expression identity.
pub impl Eq for Inst with fn equal(self, other) {
  if !physical_equal(self.owner, other.owner) {
    return false
  }
  if !opcode_identity_equal(self.opcode, other.opcode) {
    return false
  }
  if self.results.length() != other.results.length() {
    return false
  }
  for i in 0..<self.results.length() {
    if self.results[i].ty != other.results[i].ty {
      return false
    }
  }
  if self.operands.length() != other.operands.length() {
    return false
  }
  for i in 0..<self.operands.length() {
    if self.operands[i].id != other.operands[i].id {
      return false
    }
  }
  true
}

///|
fn hash_opcode_identity(opcode : Opcode, hasher : Hasher) -> Unit {
  hasher.combine(opcode)
}

///|
fn opcode_identity_equal(lhs : Opcode, rhs : Opcode) -> Bool {
  lhs == rhs
}

///|
fn Inst::Inst(
  owner : Ref[FunctionOwnerContext],
  id : InstId,
  opcode : Opcode,
  args : Array[Value],
  results : Array[Value],
  metadata~ : Array[Metadata] = [],
) -> Inst {
  { owner, id, results, opcode, args, operands: args, metadata, }
}

///|
pub fn Inst::add_metadata(self : Inst, metadata : Metadata) -> Unit {
  self.metadata.push(metadata)
}

///|
/// Change the operation without replacing result identities. Operand/result
/// arity and types must match the new opcode when the function is verified.
pub fn Inst::set_opcode(self : Inst, opcode : Opcode) -> Unit {
  if reject_foreign_opcode_entities(self.owner, opcode) {
    return
  }
  self.opcode = opcode
}

///|
/// Get primary result of this instruction (first result or None)
#inline
pub fn Inst::first_result(self : Inst) -> Value? {
  if self.results.length() > 0 {
    Some(self.results[0])
  } else {
    None
  }
}

///|
/// Scalar accesses take a base, followed by the stored value for stores.
/// The final i64 operand supplies the byte offset unless the opcode carries
/// an immediate displacement (the At variants). Both use 64-bit address arithmetic.
#derive(Debug, Eq, Hash)
pub(all) enum MemoryOp {
  Atomic(AtomicMemoryOp)
  Load(Type)
  Store(Type)
  LoadNarrow(Type, Int32, Bool)
  StoreNarrow(Int32)
  LoadAt(Type, Int64)
  StoreAt(Type, Int64)
  LoadNarrowAt(Type, Int32, Bool, Int64)
  StoreNarrowAt(Int32, Int64)
  Vector(VectorMemoryOp)
}

///|
/// The byte offset used by a scalar memory access.
pub(all) enum ScalarMemoryOffset {
  Immediate(Int64)
  Operand(Value)
}

///|
pub fn Inst::scalar_memory_offset(self : Inst) -> ScalarMemoryOffset? {
  match self.opcode {
    Memory(
      LoadAt(_, d)
      | StoreAt(_, d)
      | LoadNarrowAt(_, _, _, d)
      | StoreNarrowAt(_, d),
    ) => Some(Immediate(d))
    Memory(Load(_) | LoadNarrow(_, _, _)) =>
      self.args.get(1).map(v => Operand(v))
    Memory(Store(_) | StoreNarrow(_)) => self.args.get(2).map(v => Operand(v))
    _ => None
  }
}

///|
/// Sequentially consistent accesses; operands use the same base/offset layout
/// as ordinary memory operations, with compare-exchange taking two values.
#derive(Debug, Eq, Hash)
pub(all) enum AtomicMemoryOp {
  Load(Type, Int32)
  Store(Type, Int32)
  Rmw(Type, Int32, AtomicRmwOp)
  CompareExchange(Type, Int32)
  Fence
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum AtomicRmwOp {
  Add
  Sub
  And
  Or
  Xor
  Exchange
}

///|
/// Generic call semantics. Pointer-call operands are laid out as the callee
/// pointer followed by ordinary arguments.
#derive(Debug, Eq, Hash)
pub(all) enum CallOp {
  Direct(ExternalSymbol, Signature)
  Pointer(Int32, Int32)
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum VectorLane {
  I8
  I16
  I32
  I64
  F32
  F64
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum VectorExtension {
  None
  Signed
  Unsigned
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum VectorIntLane {
  I8
  I16
  I32
  I64
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum VectorFloatLane {
  F32
  F64
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum VectorSignedness {
  Signed
  Unsigned
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum VectorHalf {
  Low
  High
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum VectorBitwiseOp {
  Not
  And
  Or
  Xor
  Bitselect
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum VectorPredicateOp {
  AnyTrue
  AllTrue(VectorIntLane)
  Bitmask(VectorIntLane)
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum VectorIntUnaryOp {
  Abs
  Neg
  Popcnt
  Extend(VectorHalf, VectorSignedness)
  ExtAddPairwise(VectorSignedness)
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum VectorIntBinaryOp {
  Add
  Sub
  Mul
  AddSaturating(VectorSignedness)
  SubSaturating(VectorSignedness)
  Min(VectorSignedness)
  Max(VectorSignedness)
  AverageUnsigned
  ExtMul(VectorHalf, VectorSignedness)
  Dot16To32Signed
  Q15MulrSaturating
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum VectorIntShiftOp {
  Left
  Right(VectorSignedness)
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum VectorIntCompareOp {
  Eq
  Ne
  Lt(VectorSignedness)
  Gt(VectorSignedness)
  Le(VectorSignedness)
  Ge(VectorSignedness)
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum VectorFloatUnaryOp {
  Abs
  Neg
  Sqrt
  Ceil
  Floor
  Trunc
  Nearest
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum VectorFloatBinaryOp {
  Add
  Sub
  Mul
  Div
  Min
  Max
  PseudoMin
  PseudoMax
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum VectorFloatCompareOp {
  Eq
  Ne
  Lt
  Gt
  Le
  Ge
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum VectorConversionOp {
  TruncSatF32ToI32(VectorSignedness)
  TruncSatF64ToI32Zero(VectorSignedness)
  ConvertI32ToF32(VectorSignedness)
  ConvertLowI32ToF64(VectorSignedness)
  DemoteF64ToF32Zero
  PromoteLowF32ToF64
}

///|
/// Vector memory operations consume an already checked effective address.
/// Source-language memory indices, alignment hints, and offsets belong to the
/// frontend.
#derive(Debug, Eq, Hash)
pub(all) enum VectorMemoryOp {
  LoadExtend(VectorIntLane, VectorSignedness)
  LoadSplat(VectorIntLane)
  LoadZero(VectorIntLane)
  LoadLane(VectorIntLane, Int32)
  StoreLane(VectorIntLane, Int32)
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum VectorFmaOp {
  Add
  NegatedAdd
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum VectorRelaxedOp {
  Swizzle
  TruncF32ToI32(VectorSignedness)
  TruncF64ToI32Zero(VectorSignedness)
  Fma(VectorFloatLane, VectorFmaOp)
  LaneSelect(VectorIntLane)
  Min(VectorFloatLane)
  Max(VectorFloatLane)
  Q15MulrSigned
  Dot8To16Signed
  Dot8To32AddSigned
}

///|
/// Language-neutral V128 operations normalized by semantic family.
#derive(Debug, Eq, Hash)
pub(all) enum VectorOp {
  Const(Bytes)
  Splat(VectorLane)
  ExtractLane(VectorLane, VectorExtension, Int32)
  ReplaceLane(VectorLane, Int32)
  Shuffle(FixedArray[Int32])
  Swizzle
  Bitwise(VectorBitwiseOp)
  Predicate(VectorPredicateOp)
  IntUnary(VectorIntUnaryOp, VectorIntLane)
  IntBinary(VectorIntBinaryOp, VectorIntLane)
  IntShift(VectorIntShiftOp, VectorIntLane)
  IntCompare(VectorIntCompareOp, VectorIntLane)
  Narrow(VectorIntLane, VectorSignedness)
  FloatUnary(VectorFloatUnaryOp, VectorFloatLane)
  FloatBinary(VectorFloatBinaryOp, VectorFloatLane)
  FloatCompare(VectorFloatCompareOp, VectorFloatLane)
  Convert(VectorConversionOp)
  Relaxed(VectorRelaxedOp)
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum IntBinaryOp {
  Add
  Sub
  Mul
  UnsignedMulHigh
  SignedMulHigh
  SignedDiv
  UnsignedDiv
  SignedRem
  UnsignedRem
  And
  Or
  Xor
  ShiftLeft
  SignedShiftRight
  UnsignedShiftRight
  RotateLeft
  RotateRight
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum IntUnaryOp {
  Not
  CountLeadingZeros
  CountTrailingZeros
  PopulationCount
  ReverseBytes
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum FloatBinaryOp {
  Add
  Sub
  Mul
  Div
  Min
  Max
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum FloatUnaryOp {
  Neg
  Abs
  Sqrt
  Ceil
  Floor
  Trunc
  Nearest
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum ConversionOp {
  IntReduce
  SignedExtend
  UnsignedExtend
  FloatPromote
  FloatDemote
  FloatToSignedInt
  FloatToUnsignedInt
  FloatToSignedIntSaturating
  FloatToUnsignedIntSaturating
  SignedIntToFloat
  UnsignedIntToFloat
  Bitcast
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum ScalarOp {
  IntConst(Int64)
  FloatConst32(UInt32)
  FloatConst64(UInt64)
  IntBinary(IntBinaryOp)
  IntUnary(IntUnaryOp)
  IntCompare(IntCC)
  FloatBinary(FloatBinaryOp)
  FloatUnary(FloatUnaryOp)
  FloatCompare(FloatCC)
  Convert(ConversionOp)
  SignExtendFrom(Int32)
  Select
  Copy
}

///|
/// Opcode - the operation performed by an instruction
#derive(Debug, Eq, Hash)
pub(all) enum Opcode {
  // Language-neutral scalar operations.
  Scalar(ScalarOp)

  // Function calls
  Call(CallOp)

  // Generic memory operations.
  Memory(MemoryOp)

  // Function-scoped context and embedding values.
  GlobalValue(GlobalValue)

  // Dialect extension operations. The core IR treats these conservatively;
  // dialect-owned packages define the opcode set, builders, validation rules,
  // and lowering behavior.
  Ext(ExtOp, Signature)

  // Language-neutral vector operations.
  Vector(VectorOp)
}

///|
pub impl Show for Opcode with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
fn reject_foreign_opcode_entities(
  owner : Ref[FunctionOwnerContext],
  opcode : Opcode,
) -> Bool {
  if opcode is GlobalValue(global_value) &&
    !physical_equal(owner, global_value.owner) {
    owner.val.record_construction_error(
      ForeignGlobalValue(global_value_id=global_value.id),
    )
    return true
  }
  false
}

///|
/// Integer comparison condition codes
#derive(Debug, Eq, Hash)
pub(all) enum IntCC {
  Eq // Equal
  Ne // Not equal
  Slt // Signed less than
  Sle // Signed less than or equal
  Sgt // Signed greater than
  Sge // Signed greater than or equal
  Ult // Unsigned less than
  Ule // Unsigned less than or equal
  Ugt // Unsigned greater than
  Uge // Unsigned greater than or equal
}

///|
/// Floating point comparison condition codes
#derive(Debug, Eq, Hash)
pub(all) enum FloatCC {
  Eq // Equal (ordered)
  Ne // Not equal (unordered)
  Lt // Less than (ordered)
  Le // Less than or equal (ordered)
  Gt // Greater than (ordered)
  Ge // Greater than or equal (ordered)
}

///|
/// Terminator - how a basic block ends
#derive(Debug)
pub(all) enum Terminator {
  // Unconditional jump
  Jump(Int32, Array[Value]) // target block, arguments

  // Conditional branch
  Branch(Value, Int32, Array[Value], Int32, Array[Value])
  Brz(Value, Int32, Int32) // condition, true block, false block
  Brnz(Value, Int32, Int32) // condition, true block, false block

  // Multi-way branch (for br_table)
  BrTable(Value, Array[Int32], Int32) // index, targets, default

  // Return from function
  Return(Array[Value]) // return values

  // Trap/Unreachable
  Trap(@native_types.TrapReason, String?) // Reason and optional diagnostic message
  TrapExit(String)
}

///|
/// Function - a complete mutable IR function.
///
/// The public fields are exposed for zero-copy inspection. Callers must not
/// mutate `params`, `results`, `blocks`, `external_symbols`, or the ID counters
/// directly. Use `FunctionBuilder` and the checked `Function`/`Block` methods
/// for structural changes. A function must be verified after its final
/// mutation and immediately before optimization or lowering.
pub struct Function {
  priv owner : Ref[FunctionOwnerContext]
  name : String
  params : Array[(Value, Type)] // Function parameters
  results : Array[Type] // Return types
  blocks : Array[Block] // Basic blocks (block 0 is entry)
  priv values : Array[ValueData]
  priv instructions : Array[Inst]
  external_symbols : Array[ExternalSymbol]
  global_values : Array[(GlobalValue, GlobalValueData)]
  mut next_value_id : Int32 // For generating unique value IDs
  mut next_inst_id : Int32
  mut next_block_id : Int32 // For generating unique block IDs
  mut next_global_value_id : Int32
}

///|
pub impl Debug for Function with fn to_repr(self) {
  Repr::record({
    "name": Repr(self.name),
    "params": Repr(self.params),
    "results": Repr(self.results),
    "blocks": Repr(self.blocks),
    "external_symbols": Repr(self.external_symbols),
    "global_values": Repr(self.global_values),
    "next_value_id": Repr(self.next_value_id),
    "next_inst_id": Repr(self.next_inst_id),
    "next_block_id": Repr(self.next_block_id),
    "next_global_value_id": Repr(self.next_global_value_id),
  })
}

///|
pub fn Function::Function(name : String) -> Function {
  {
    owner: Ref(FunctionOwnerContext()),
    name,
    params: [],
    results: [],
    blocks: [],
    values: [],
    instructions: [],
    external_symbols: [],
    global_values: [],
    next_value_id: 0,
    next_inst_id: 0,
    next_block_id: 0,
    next_global_value_id: 0,
  }
}

///|
/// Create a function whose declared signature is materialized as explicit
/// parameter values and result types.
pub fn Function::with_signature(
  name : String,
  signature : Signature,
) -> Function {
  let func = Function(name)
  for ty in signature.params {
    func.add_param(ty) |> ignore
  }
  for ty in signature.results {
    func.add_result(ty)
  }
  func
}

///|
/// Return a declared function parameter by position.
pub fn Function::param(self : Function, index : Int32) -> Value? {
  if index >= 0 && index < self.params.length() {
    Some(self.params[index].0)
  } else {
    None
  }
}

///|
/// Return a signature snapshot derived from the explicit function contract.
pub fn Function::signature(self : Function) -> Signature {
  Signature([ for param in self.params => param.1 ], self.results.copy())
}

///|
/// Create a new value with a unique ID
pub fn Function::new_value(self : Function, ty : Type) -> Value {
  let id = self.next_value_id
  self.next_value_id = self.next_value_id + 1
  self.values.push({ ty, definition: Undefined, })
  Value(self.owner, id, ty)
}

///|
fn Function::define_value(
  self : Function,
  value : Value,
  definition : ValueDefinition,
) -> Unit {
  if reject_foreign_value(self.owner, value) {
    return
  }
  if value.id < 0 || value.id >= self.values.length() {
    self.record_construction_error(UndefinedValue(value_id=value.id))
    return
  }
  if self.values[value.id].definition != Undefined {
    self.record_construction_error(DuplicateValueDefinition(value_id=value.id))
    return
  }
  self.values[value.id] = { ..self.values[value.id], definition, }
}

///|
fn Function::add_block_param(
  self : Function,
  block : Block,
  value : Value,
  ty : Type,
) -> Unit {
  if !self.owns_block(block) {
    self.record_construction_error(ForeignBlock(block_id=block.id))
    return
  }
  let param_index = block.params.length()
  block.add_param(value, ty)
  self.define_value(value, BlockParameter(block.id, param_index))
}

///|
/// Append a fresh SSA block parameter. The transformation must also append
/// its arguments on every incoming edge before verifying the function.
pub fn Function::append_block_param(
  self : Function,
  block : Block,
  ty : Type,
) -> Value {
  let value = self.new_value(ty)
  self.add_block_param(block, value, ty)
  value
}

///|
/// Keep and reorder a block's existing parameters while updating their DFG
/// definitions atomically with the layout mutation.
pub fn Function::retain_block_params(
  self : Function,
  block : Block,
  keep : Array[Int32],
) -> Unit {
  if !self.owns_block(block) {
    self.record_construction_error(ForeignBlock(block_id=block.id))
    return
  }
  let old_params = block.params.copy()
  let seen = Array::make(old_params.length(), false)
  for old_index in keep {
    if old_index < 0 || old_index >= old_params.length() || seen[old_index] {
      self.record_construction_error(
        UnverifiableInstruction(
          message="block parameter retention contains an invalid or duplicate index",
        ),
      )
      return
    }
    seen[old_index] = true
  }
  for old_index, item in old_params {
    let (value, _) = item
    if value.id < 0 ||
      value.id >= self.values.length() ||
      self.values[value.id].definition != BlockParameter(block.id, old_index) {
      self.record_construction_error(
        DuplicateValueDefinition(value_id=value.id),
      )
      return
    }
  }
  for item in old_params {
    self.values[item.0.id] = {
      ..self.values[item.0.id],
      definition: Undefined,
    }
  }
  block.params.clear()
  for new_index, old_index in keep {
    let item = old_params[old_index]
    block.params.push(item)
    self.values[item.0.id] = {
      ..self.values[item.0.id],
      definition: BlockParameter(block.id, new_index),
    }
  }
}

///|
/// Create a new basic block
pub fn Function::new_block(self : Function, params : Array[Value]) -> Block {
  if reject_foreign_values(self.owner, params) {
    return Block(self.owner, self.next_block_id)
  }
  let block = self.new_block0()
  for param in params {
    self.add_block_param(block, param, param.ty)
  }
  block
}

///|
pub fn Function::new_block0(self : Function) -> Block {
  let id = self.next_block_id
  self.next_block_id = id + 1
  let block = Block(self.owner, id)
  self.blocks.push(block)
  block
}

///|
/// Remove blocks rejected by a stable predicate and delete their instructions.
pub fn Function::retain_blocks(self : Function, keep : (Block) -> Bool) -> Unit {
  for block in self.blocks {
    if !keep(block) {
      for inst_id in block.instructions {
        self.owner.val.mark_instruction_deleted(inst_id)
      }
    }
  }
  self.blocks.retain(keep)
}

///|
pub fn Function::new_inst(
  self : Function,
  opcode : Opcode,
  args : Array[Value],
  results : Array[Value],
) -> Inst {
  match self.try_new_inst(opcode, args, results) {
    Some(id) => self.instruction_at(id)
    None => Inst(self.owner, self.next_inst_id, opcode, [], [])
  }
}

///|
fn Function::try_new_inst(
  self : Function,
  opcode : Opcode,
  args : Array[Value],
  results : Array[Value],
  metadata~ : Array[Metadata] = [],
) -> InstId? {
  if reject_foreign_values(self.owner, args) ||
    reject_foreign_values(self.owner, results) ||
    reject_foreign_opcode_entities(self.owner, opcode) {
    return None
  }
  let id = self.next_inst_id
  self.next_inst_id = id + 1
  self.instructions.push(Inst(self.owner, id, opcode, args, results, metadata~))
  for result_index in 0..<results.length() {
    self.define_value(
      results[result_index],
      InstructionResult(id, result_index),
    )
  }
  Some(id)
}

///|
fn Function::owns_value(self : Function, value : Value) -> Bool {
  physical_equal(self.owner, value.owner)
}

///|
fn Function::owns_block(self : Function, block : Block) -> Bool {
  physical_equal(self.owner, block.owner)
}

///|
fn Function::owns_inst(self : Function, inst : Inst) -> Bool {
  physical_equal(self.owner, inst.owner) &&
  inst.id >= 0 &&
  inst.id < self.instructions.length() &&
  physical_equal(self.instructions[inst.id], inst)
}

///|
/// Look up a stable arena ID, independent of the current block layout.
/// Panics on an out-of-bounds ID. Use `instruction_by_id` for fallible lookups.
#inline
pub fn Function::instruction_at(self : Function, inst_id : InstId) -> Inst {
  self.instructions[inst_id]
}

///|
pub fn Function::instruction_by_id(self : Function, inst_id : InstId) -> Inst? {
  self.instructions.get(inst_id)
}

///|
/// Discard a same-function instruction that was never placed or was detached.
/// Verification rejects discarded instructions still present in a block or
/// whose results are still used. Arena IDs are never reused.
pub fn Function::discard_inst(self : Function, inst : Inst) -> Unit {
  if !self.owns_inst(inst) {
    self.record_construction_error(ForeignInstruction(inst_id=inst.id))
    return
  }
  self.owner.val.mark_instruction_deleted(inst.id)
}

///|
/// Return a zero-copy view of one block's stable instruction IDs.
///
/// The view remains valid until that block's layout is mutated.
pub fn Function::block_instruction_ids(
  self : Function,
  block : Block,
) -> ArrayView[InstId] {
  if !self.owns_block(block) {
    let empty : Array[InstId] = []
    return empty[:]
  }
  block.instructions[:]
}

///|
/// Return the instruction at one position in a block's layout.
pub fn Function::block_instruction_at(
  self : Function,
  block : Block,
  index : Int32,
) -> Inst? {
  if !self.owns_block(block) ||
    index < 0 ||
    index >= block.instructions.length() {
    return None
  }
  self.instruction_by_id(block.instructions[index])
}

///|
/// Look up the defining instruction of a same-function SSA value, including
/// detached definitions. Parameters and foreign values have no instruction.
pub fn Function::defining_inst(self : Function, value : Value) -> Inst? {
  if !self.owns_value(value) || value.id < 0 || value.id >= self.values.length() {
    return None
  }
  guard self.values[value.id].definition is InstructionResult(inst_id, _) else {
    return None
  }
  self.instruction_by_id(inst_id)
}

///|
fn Function::owns_global_value(
  self : Function,
  global_value : GlobalValue,
) -> Bool {
  physical_equal(self.owner, global_value.owner)
}

///|
fn Function::record_construction_error(
  self : Function,
  error : VerifyError,
) -> Unit {
  self.owner.val.record_construction_error(error)
}

///|
/// Add a parameter to the function
pub fn Function::add_param(self : Function, ty : Type) -> Value {
  let v = self.new_value(ty)
  let param_index = self.params.length()
  self.params.push((v, ty))
  self.define_value(v, FunctionParameter(param_index))
  v
}

///|
/// Add a result type to the function
pub fn Function::add_result(self : Function, ty : Type) -> Unit {
  self.results.push(ty)
}

///|
pub fn Function::declare_external_symbol(
  self : Function,
  name : String,
) -> ExternalSymbol {
  let symbol = ExternalSymbol(name)
  self.external_symbols.push(symbol)
  symbol
}

///|
/// Declare or reuse an identical function-scoped global value.
pub fn Function::declare_global_value(
  self : Function,
  data : GlobalValueData,
) -> GlobalValue {
  for entry in self.global_values {
    if entry.1 == data {
      return entry.0
    }
  }
  let global_value : GlobalValue = GlobalValue(
    self.owner,
    self.next_global_value_id,
  )
  self.next_global_value_id = self.next_global_value_id + 1
  self.global_values.push((global_value, data))
  global_value
}

///|
/// Return the declaration for an owned global-value handle.
pub fn Function::global_value_data(
  self : Function,
  global_value : GlobalValue,
) -> GlobalValueData? {
  if !self.owns_global_value(global_value) ||
    global_value.id < 0 ||
    global_value.id >= self.global_values.length() {
    return None
  }
  let entry = self.global_values[global_value.id]
  if entry.0.id != global_value.id {
    return None
  }
  Some(entry.1)
}
