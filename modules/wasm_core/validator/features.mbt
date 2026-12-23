///|
/// Core validation policy shared by compilers, interpreters and tools.
#derive(Eq, Debug)
pub struct WasmFeatures {
  bulk_memory : Bool
  stack_switching : Bool
  gc : Bool
  function_references : Bool
  reference_types : Bool
  simd : Bool
  relaxed_simd : Bool
  multi_memory : Bool
  memory64 : Bool
  custom_page_sizes : Bool
  threads : Bool
  shared_memory : Bool
  exceptions : Bool
  tail_call : Bool
  multi_value : Bool
  extended_const : Bool
  mutable_globals : Bool
  sign_extension : Bool
  saturating_float_to_int : Bool
}

///|
/// Default Core policy with optional bulk-memory and stack-switching settings.
/// Use WasmFeatures::resolve for explicit proposal settings.
pub fn WasmFeatures::WasmFeatures(
  bulk_memory~ : Bool = true,
  stack_switching~ : Bool = false,
) -> WasmFeatures {
  {
    bulk_memory,
    stack_switching,
    gc: true,
    function_references: true,
    reference_types: true,
    simd: true,
    relaxed_simd: true,
    multi_memory: true,
    memory64: true,
    custom_page_sizes: true,
    threads: true,
    shared_memory: true,
    exceptions: true,
    tail_call: true,
    multi_value: true,
    extended_const: true,
    mutable_globals: true,
    sign_extension: true,
    saturating_float_to_int: true,
  }
}

///|
pub const FEATURE_BIT_BULK_MEMORY : Int32 = 1 << 0

///|
pub const FEATURE_BIT_STACK_SWITCHING : Int32 = 1 << 1

///|
pub const FEATURE_BIT_GC : Int32 = 1 << 2

///|
pub const FEATURE_BIT_FUNCTION_REFERENCES : Int32 = 1 << 3

///|
pub const FEATURE_BIT_REFERENCE_TYPES : Int32 = 1 << 4

///|
pub const FEATURE_BIT_SIMD : Int32 = 1 << 5

///|
pub const FEATURE_BIT_RELAXED_SIMD : Int32 = 1 << 6

///|
pub const FEATURE_BIT_MULTI_MEMORY : Int32 = 1 << 7

///|
pub const FEATURE_BIT_MEMORY64 : Int32 = 1 << 8

///|
pub const FEATURE_BIT_CUSTOM_PAGE_SIZES : Int32 = 1 << 9

///|
pub const FEATURE_BIT_THREADS : Int32 = 1 << 10

///|
pub const FEATURE_BIT_SHARED_MEMORY : Int32 = 1 << 11

///|
pub const FEATURE_BIT_EXCEPTIONS : Int32 = 1 << 12

///|
pub const FEATURE_BIT_TAIL_CALL : Int32 = 1 << 13

///|
pub const FEATURE_BIT_MULTI_VALUE : Int32 = 1 << 14

///|
pub const FEATURE_BIT_EXTENDED_CONST : Int32 = 1 << 15

///|
pub const FEATURE_BIT_MUTABLE_GLOBALS : Int32 = 1 << 16

///|
pub const FEATURE_BIT_SIGN_EXTENSION : Int32 = 1 << 17

///|
pub const FEATURE_BIT_SATURATING_FLOAT_TO_INT : Int32 = 1 << 18

///|
/// Deterministic 19-bit encoding of every proposal flag in `WasmFeatures`.
pub fn WasmFeatures::to_bits(self : WasmFeatures) -> Int32 {
  let mut bits = 0
  if self.bulk_memory {
    bits = bits | FEATURE_BIT_BULK_MEMORY
  }
  if self.stack_switching {
    bits = bits | FEATURE_BIT_STACK_SWITCHING
  }
  if self.gc {
    bits = bits | FEATURE_BIT_GC
  }
  if self.function_references {
    bits = bits | FEATURE_BIT_FUNCTION_REFERENCES
  }
  if self.reference_types {
    bits = bits | FEATURE_BIT_REFERENCE_TYPES
  }
  if self.simd {
    bits = bits | FEATURE_BIT_SIMD
  }
  if self.relaxed_simd {
    bits = bits | FEATURE_BIT_RELAXED_SIMD
  }
  if self.multi_memory {
    bits = bits | FEATURE_BIT_MULTI_MEMORY
  }
  if self.memory64 {
    bits = bits | FEATURE_BIT_MEMORY64
  }
  if self.custom_page_sizes {
    bits = bits | FEATURE_BIT_CUSTOM_PAGE_SIZES
  }
  if self.threads {
    bits = bits | FEATURE_BIT_THREADS
  }
  if self.shared_memory {
    bits = bits | FEATURE_BIT_SHARED_MEMORY
  }
  if self.exceptions {
    bits = bits | FEATURE_BIT_EXCEPTIONS
  }
  if self.tail_call {
    bits = bits | FEATURE_BIT_TAIL_CALL
  }
  if self.multi_value {
    bits = bits | FEATURE_BIT_MULTI_VALUE
  }
  if self.extended_const {
    bits = bits | FEATURE_BIT_EXTENDED_CONST
  }
  if self.mutable_globals {
    bits = bits | FEATURE_BIT_MUTABLE_GLOBALS
  }
  if self.sign_extension {
    bits = bits | FEATURE_BIT_SIGN_EXTENSION
  }
  if self.saturating_float_to_int {
    bits = bits | FEATURE_BIT_SATURATING_FLOAT_TO_INT
  }
  bits
}

///|
/// Verify that every feature bit recorded in `required_bits` is enabled by this
/// validation policy, raising `DisabledFeature` for the first missing proposal.
pub fn WasmFeatures::check_required_bits(
  self : WasmFeatures,
  required_bits : Int32,
) -> Unit raise ValidationError {
  let missing = required_bits & (self.to_bits() ^ -1)
  if missing == 0 {
    return
  }
  for
    pair in [
      (FEATURE_BIT_BULK_MEMORY, "bulk-memory"),
      (FEATURE_BIT_STACK_SWITCHING, "stack-switching"),
      (FEATURE_BIT_GC, "gc"),
      (FEATURE_BIT_FUNCTION_REFERENCES, "function-references"),
      (FEATURE_BIT_REFERENCE_TYPES, "reference-types"),
      (FEATURE_BIT_SIMD, "simd"),
      (FEATURE_BIT_RELAXED_SIMD, "relaxed-simd"),
      (FEATURE_BIT_MULTI_MEMORY, "multi-memory"),
      (FEATURE_BIT_MEMORY64, "memory64"),
      (FEATURE_BIT_CUSTOM_PAGE_SIZES, "custom-page-sizes"),
      (FEATURE_BIT_THREADS, "threads"),
      (FEATURE_BIT_SHARED_MEMORY, "shared-memory"),
      (FEATURE_BIT_EXCEPTIONS, "exceptions"),
      (FEATURE_BIT_TAIL_CALL, "tail-call"),
      (FEATURE_BIT_MULTI_VALUE, "multi-value"),
      (FEATURE_BIT_EXTENDED_CONST, "extended-const"),
      (FEATURE_BIT_MUTABLE_GLOBALS, "mutable-globals"),
      (FEATURE_BIT_SIGN_EXTENSION, "sign-extension"),
      (FEATURE_BIT_SATURATING_FLOAT_TO_INT, "saturating-float-to-int"),
    ] {
    if (missing & pair.0) != 0 {
      raise DisabledFeature(pair.1, None)
    }
  }
}

///|
/// The path from an explicitly enabled proposal to a disabled prerequisite.
pub(all) suberror FeatureConflict {
  FeatureConflict(Array[String])
}

///|
/// Direct Core proposal dependencies in topological order, dependents first.
pub fn proposal_dependencies() -> Array[(String, String)] {
  [
    ("gc", "function-references"),
    ("function-references", "reference-types"),
    ("relaxed-simd", "simd"),
  ]
}

///|
/// Omitted proposals inherit the baseline unless an explicit setting implies
/// another value. Explicit contradictions raise FeatureConflict.
///
/// ```mbt check
/// test {
///   let policy = @validator.WasmFeatures::resolve(all_proposals=false, gc=true)
///   assert_true(policy.function_references && policy.reference_types)
///   assert_false(policy.simd)
/// }
/// ```
pub fn WasmFeatures::resolve(
  all_proposals? : Bool,
  bulk_memory? : Bool,
  stack_switching? : Bool,
  gc? : Bool,
  function_references? : Bool,
  reference_types? : Bool,
  simd? : Bool,
  relaxed_simd? : Bool,
  multi_memory? : Bool,
  memory64? : Bool,
  custom_page_sizes? : Bool,
  threads? : Bool,
  shared_memory? : Bool,
  exceptions? : Bool,
  tail_call? : Bool,
  multi_value? : Bool,
  extended_const? : Bool,
  mutable_globals? : Bool,
  sign_extension? : Bool,
  saturating_float_to_int? : Bool,
) -> WasmFeatures raise FeatureConflict {
  let defaults = WasmFeatures()
  fn enabled(setting : Bool?, default_ : Bool) -> Bool {
    setting.unwrap_or(all_proposals.unwrap_or(default_))
  }
  let settings = {
    "gc": gc,
    "function-references": function_references,
    "reference-types": reference_types,
    "simd": simd,
    "relaxed-simd": relaxed_simd,
  }
  let dependencies = proposal_dependencies()
  // Propagate explicit requests first, retaining the path for diagnostics.
  let paths : Map[String, Array[String]] = Map([])
  for (name, required) in dependencies {
    if settings[name] == Some(true) {
      let path = paths.get(name).unwrap_or([name]) + [required]
      if settings[required] == Some(false) {
        raise FeatureConflict(path)
      }
      settings[required] = Some(true)
      paths[required] = path
    }
  }
  // Walk back from disabled prerequisites to their implicit dependents.
  for i = dependencies.length() - 1; i >= 0; i = i - 1 {
    let (dependent, required) = dependencies[i]
    if settings[required] == Some(false) {
      settings[dependent] = Some(false)
    }
  }
  {
    bulk_memory: enabled(bulk_memory, defaults.bulk_memory),
    stack_switching: enabled(stack_switching, defaults.stack_switching),
    gc: enabled(settings["gc"], defaults.gc),
    function_references: enabled(
      settings["function-references"],
      defaults.function_references,
    ),
    reference_types: enabled(
      settings["reference-types"],
      defaults.reference_types,
    ),
    simd: enabled(settings["simd"], defaults.simd),
    relaxed_simd: enabled(settings["relaxed-simd"], defaults.relaxed_simd),
    multi_memory: enabled(multi_memory, defaults.multi_memory),
    memory64: enabled(memory64, defaults.memory64),
    custom_page_sizes: enabled(custom_page_sizes, defaults.custom_page_sizes),
    threads: enabled(threads, defaults.threads),
    shared_memory: enabled(shared_memory, defaults.shared_memory),
    exceptions: enabled(exceptions, defaults.exceptions),
    tail_call: enabled(tail_call, defaults.tail_call),
    multi_value: enabled(multi_value, defaults.multi_value),
    extended_const: enabled(extended_const, defaults.extended_const),
    mutable_globals: enabled(mutable_globals, defaults.mutable_globals),
    sign_extension: enabled(sign_extension, defaults.sign_extension),
    saturating_float_to_int: enabled(
      saturating_float_to_int,
      defaults.saturating_float_to_int,
    ),
  }
}

///|
fn require_feature(
  enabled : Bool,
  name : String,
  used~ : Ref[Int32]? = None,
  bit~ : Int32 = 0,
) -> Unit raise ValidationError {
  if used is Some(recorded) {
    recorded.val = recorded.val | bit
  }
  if !enabled {
    raise DisabledFeature(name, None)
  }
}

///|
fn WasmFeatures::check_type(
  self : WasmFeatures,
  ty : @types.ValueType,
  used~ : Ref[Int32]? = None,
) -> Unit raise ValidationError {
  match ty {
    I32 | I64 | F32 | F64 => ()
    V128 => require_feature(self.simd, "simd", used~, bit=FEATURE_BIT_SIMD)
    FuncRef | ExternRef =>
      require_feature(
        self.reference_types,
        "reference-types",
        used~,
        bit=FEATURE_BIT_REFERENCE_TYPES,
      )
    RefFunc | RefExtern | RefFuncTyped(_) | RefNullFuncTyped(_) =>
      require_feature(
        self.function_references,
        "function-references",
        used~,
        bit=FEATURE_BIT_FUNCTION_REFERENCES,
      )
    ExnRef | NullExnRef =>
      require_feature(
        self.exceptions,
        "exceptions",
        used~,
        bit=FEATURE_BIT_EXCEPTIONS,
      )
    ContRef
    | RefCont
    | RefContTyped(_)
    | RefNullContTyped(_)
    | NullContRef
    | RefNoCont =>
      require_feature(
        self.stack_switching,
        "stack-switching",
        used~,
        bit=FEATURE_BIT_STACK_SWITCHING,
      )
    _ => require_feature(self.gc, "gc", used~, bit=FEATURE_BIT_GC)
  }
}

///|
fn WasmFeatures::check_instruction(
  self : WasmFeatures,
  op : @types.Instruction,
  used~ : Ref[Int32]? = None,
) -> Unit raise ValidationError {
  match op {
    StructNew(_)
    | StructNewDefault(_)
    | StructGet(_, _)
    | StructGetS(_, _)
    | StructGetU(_, _)
    | StructSet(_, _)
    | ArrayNew(_)
    | ArrayNewDefault(_)
    | ArrayNewFixed(_, _)
    | ArrayNewData(_, _)
    | ArrayNewElem(_, _)
    | ArrayGet(_)
    | ArrayGetS(_)
    | ArrayGetU(_)
    | ArraySet(_)
    | ArrayLen
    | ArrayFill(_)
    | ArrayCopy(_, _)
    | ArrayInitData(_, _)
    | ArrayInitElem(_, _)
    | RefEqInstr
    | RefI31
    | I31GetS
    | I31GetU
    | AnyConvertExtern
    | ExternConvertAny =>
      require_feature(self.gc, "gc", used~, bit=FEATURE_BIT_GC)
    RefTest(t) | RefTestNull(t) | RefCast(t) | RefCastNull(t) => {
      require_feature(self.gc, "gc", used~, bit=FEATURE_BIT_GC)
      self.check_type(t, used~)
    }
    BrOnCast(_, a, b) | BrOnCastFail(_, a, b) => {
      require_feature(self.gc, "gc", used~, bit=FEATURE_BIT_GC)
      self.check_type(a, used~)
      self.check_type(b, used~)
    }
    RefNull(t) => {
      require_feature(
        self.reference_types,
        "reference-types",
        used~,
        bit=FEATURE_BIT_REFERENCE_TYPES,
      )
      self.check_type(t, used~)
    }
    RefIsNull
    | RefFunc(_)
    | TableGet(_)
    | TableSet(_)
    | TableSize(_)
    | TableGrow(_)
    | TableFill(_) =>
      require_feature(
        self.reference_types,
        "reference-types",
        used~,
        bit=FEATURE_BIT_REFERENCE_TYPES,
      )
    SelectTyped(types) => {
      require_feature(
        self.reference_types,
        "reference-types",
        used~,
        bit=FEATURE_BIT_REFERENCE_TYPES,
      )
      for ty in types {
        self.check_type(ty, used~)
      }
    }
    CallRef(_) | RefAsNonNull | BrOnNull(_) | BrOnNonNull(_) =>
      require_feature(
        self.function_references,
        "function-references",
        used~,
        bit=FEATURE_BIT_FUNCTION_REFERENCES,
      )
    ReturnCallRef(_) => {
      require_feature(
        self.function_references,
        "function-references",
        used~,
        bit=FEATURE_BIT_FUNCTION_REFERENCES,
      )
      require_feature(
        self.tail_call,
        "tail-call",
        used~,
        bit=FEATURE_BIT_TAIL_CALL,
      )
    }
    ReturnCall(_) | ReturnCallIndirect(_, _) =>
      require_feature(
        self.tail_call,
        "tail-call",
        used~,
        bit=FEATURE_BIT_TAIL_CALL,
      )
    Throw(_)
    | ThrowRef
    | TryTable(_, _, _)
    | ResumeThrow(_, _, _)
    | ResumeThrowRef(_, _) =>
      require_feature(
        self.exceptions,
        "exceptions",
        used~,
        bit=FEATURE_BIT_EXCEPTIONS,
      )
    Atomic(_, _, _, _) =>
      require_feature(self.threads, "threads", used~, bit=FEATURE_BIT_THREADS)
    I32Extend8S | I32Extend16S | I64Extend8S | I64Extend16S | I64Extend32S =>
      require_feature(
        self.sign_extension,
        "sign-extension",
        used~,
        bit=FEATURE_BIT_SIGN_EXTENSION,
      )
    I32TruncSatF32S
    | I32TruncSatF32U
    | I32TruncSatF64S
    | I32TruncSatF64U
    | I64TruncSatF32S
    | I64TruncSatF32U
    | I64TruncSatF64S
    | I64TruncSatF64U =>
      require_feature(
        self.saturating_float_to_int,
        "saturating-float-to-int",
        used~,
        bit=FEATURE_BIT_SATURATING_FLOAT_TO_INT,
      )
    _ => ()
  }
}
