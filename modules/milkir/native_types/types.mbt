///|
/// Exact target-neutral value types shared by native lowering and target VCode.
///
/// `Ptr64` is an untraced address or opaque handle. `GcRef64` is a nullable
/// managed reference and must be reported as a root at GC safepoints.
#derive(Debug, Eq, Hash)
pub(all) enum ValueType {
  I32
  I64
  F32
  F64
  V128
  Ptr64
  GcRef64
}

///|
pub impl Show for ValueType with fn output(self, logger) {
  logger.write_string(
    match self {
      I32 => "i32"
      I64 => "i64"
      F32 => "f32"
      F64 => "f64"
      V128 => "v128"
      Ptr64 => "ptr64"
      GcRef64 => "gcref64"
    },
  )
}

///|
/// Ordered logical parameters and results. ABI placement is intentionally
/// absent.
#derive(Debug, Eq, Hash)
pub(all) struct Signature {
  params : Array[ValueType]
  results : Array[ValueType]
}

///|
pub fn Signature::Signature(
  params : Array[ValueType],
  results : Array[ValueType],
) -> Signature {
  { params: params.copy(), results: results.copy(), }
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum CallProtocol {
  Internal
  Platform
}

///|
/// Function-local stack-object request used during native lowering. The id is
/// interpreted only by the current target-lowering session.
#derive(Debug, Eq, Hash)
#valtype
pub(all) struct StackObject {
  id : Int32
}

///|
/// Native call target selected during streaming lowering.
#derive(Debug, Eq, Hash)
pub(all) enum Callee {
  Internal(CodeSymbol)
  External(ExternalSymbol)
  // No result suspends the current guest. An I32 result resumes a guest
  // and selects its handler. Both directions clobber every allocatable
  // register and use adjacent guest/caller contexts for direct transfers.
  StackSwitch(ExternalSymbol, ExternalSymbol)
  // Pure machine transfer. State transitions and both landing paths live
  // in the surrounding CFG. The operand is the guest/caller context pair.
  StackExchange(resuming~ : Bool)
  Indirect
}

///|
/// Target-independent native call contract. This is ABI metadata, not an
/// instruction or an intermediate representation node.
#derive(Debug, Eq, Hash)
pub(all) struct NativeCall {
  callee : Callee
  signature : Signature
  protocol : CallProtocol
  behavior : CallBehavior
}

///|
pub fn NativeCall::NativeCall(
  callee : Callee,
  signature : Signature,
  protocol : CallProtocol,
  behavior : CallBehavior,
) -> NativeCall {
  {
    callee,
    signature: Signature(signature.params, signature.results),
    protocol,
    behavior,
  }
}

///|
pub fn NativeCall::copy(self : NativeCall) -> NativeCall {
  NativeCall(self.callee, self.signature, self.protocol, self.behavior)
}

///|
#derive(Debug, Eq, Hash)
pub(all) struct CodeSymbol {
  name : String
}

///|
pub fn CodeSymbol::CodeSymbol(name : String) -> CodeSymbol {
  { name, }
}

///|
#derive(Debug, Eq, Hash)
pub(all) struct ExternalSymbol {
  name : String
}

///|
pub fn ExternalSymbol::ExternalSymbol(name : String) -> ExternalSymbol {
  { name, }
}

///|
#derive(Debug, Eq, Hash)
pub(all) struct DataSymbol {
  name : String
}

///|
pub fn DataSymbol::DataSymbol(name : String) -> DataSymbol {
  { name, }
}

///|
/// Opaque embedding-context field identity with its semantic value type.
///
/// The identity carries no byte offset or target addressing mode. The
/// embedding target environment resolves it during target lowering.
#derive(Debug, Eq, Hash)
pub(all) struct EnvironmentField {
  name : String
  value_type : ValueType
}

///|
pub fn EnvironmentField::EnvironmentField(
  name : String,
  value_type : ValueType,
) -> EnvironmentField {
  { name, value_type, }
}

///|
/// Whether an embedding context field may be reused during one function
/// invocation.
///
/// `Stable` grants reuse permission for the invocation. `Mutable` requires each
/// operation to observe the current field value. Target lowering may
/// rematerialize either form.
#derive(Debug, Eq, Hash)
pub(all) enum EnvironmentFieldStability {
  Stable
  Mutable
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum Signedness {
  Signed
  Unsigned
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum IntegerType {
  I32
  I64
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum FloatType {
  F32
  F64
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum ConversionMode {
  Trapping
  Saturating
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum Endianness {
  Little
  Big
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum AccessWidth {
  W8
  W16
  W32
  W64
  W128
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum LoadExtension {
  None
  Signed
  Unsigned
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum MemoryEffect {
  None
  Read
  Write
  ReadWrite
}

///|
/// Canonical observable behavior of one semantic operation.
#derive(Debug, Eq, Hash)
pub(all) struct OperationSemantics {
  memory : MemoryEffect
  may_trap : Bool
  may_unwind : Bool
  gc_safepoint : Bool
  cancellation_safepoint : Bool
  returns_twice : Bool
}

///|
pub fn OperationSemantics::pure() -> OperationSemantics {
  {
    memory: None,
    may_trap: false,
    may_unwind: false,
    gc_safepoint: false,
    cancellation_safepoint: false,
    returns_twice: false,
  }
}

///|
pub fn OperationSemantics::must_preserve_if_unused(
  self : OperationSemantics,
) -> Bool {
  self.memory != None ||
  self.may_trap ||
  self.may_unwind ||
  self.gc_safepoint ||
  self.cancellation_safepoint ||
  self.returns_twice
}

///|
/// Explicit call behavior. Protocol and callee identity never imply effects.
#derive(Debug, Eq, Hash)
pub(all) struct CallBehavior {
  memory : MemoryEffect
  may_trap : Bool
  may_unwind : Bool
  gc_safepoint : Bool
  cancellation_safepoint : Bool
  returns_twice : Bool
}

///|
pub fn CallBehavior::conservative() -> CallBehavior {
  {
    memory: ReadWrite,
    may_trap: true,
    may_unwind: true,
    gc_safepoint: true,
    cancellation_safepoint: true,
    returns_twice: false,
  }
}

///|
pub fn CallBehavior::CallBehavior(
  memory : MemoryEffect,
  may_trap~ : Bool,
  may_unwind~ : Bool,
  gc_safepoint~ : Bool,
  cancellation_safepoint~ : Bool,
  returns_twice~ : Bool = false,
) -> CallBehavior {
  {
    memory,
    may_trap,
    may_unwind,
    gc_safepoint,
    cancellation_safepoint,
    returns_twice,
  }
}

///|
pub fn CallBehavior::semantics(self : CallBehavior) -> OperationSemantics {
  {
    memory: self.memory,
    may_trap: self.may_trap,
    may_unwind: self.may_unwind,
    gc_safepoint: self.gc_safepoint,
    cancellation_safepoint: self.cancellation_safepoint,
    returns_twice: self.returns_twice,
  }
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum SafepointKind {
  Gc
  Cancellation
  GcAndCancellation
}

///|
#derive(Debug, Eq, Hash)
pub(all) enum TrapReason {
  Unreachable
  IntegerDivisionByZero
  IntegerOverflow
  InvalidConversionToInteger
  MemoryOutOfBounds
  NullReference
  UnalignedAtomic
  UnsupportedOperation
  StackOverflow
  User(Int32)
}

///|
#derive(Debug, Eq, Hash)
pub(all) struct InlineOrigin {
  function_index : Int32
  byte_offset : Int64?
  caller : InlineOrigin?
}

///|
#derive(Debug, Eq, Hash)
pub(all) struct SourceLocation {
  file : String
  line : Int32
  column : Int32
  byte_offset : Int64?
  inline_origin : InlineOrigin?
}

///|
pub fn SourceLocation::SourceLocation(
  file : String,
  line : Int32,
  column : Int32,
  byte_offset~ : Int64? = None,
  inline_origin~ : InlineOrigin? = None,
) -> SourceLocation {
  { file, line, column, byte_offset, inline_origin, }
}

///|
pub fn SourceLocation::is_valid(self : SourceLocation) -> Bool {
  let mut frame = self.inline_origin
  while frame is Some(origin) {
    if origin.function_index < 0 || origin.byte_offset.unwrap_or(0L) < 0L {
      return false
    }
    frame = origin.caller
  }
  !self.file.is_empty() &&
  self.line >= 0 &&
  self.column >= 0 &&
  (match self.byte_offset {
    Some(offset) => offset >= 0L
    None => true
  })
}
