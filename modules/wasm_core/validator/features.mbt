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
/// Default policy for the legacy bulk-memory and stack-switching options.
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
/// Deterministic 19-bit encoding of every proposal flag in `WasmFeatures`.
pub fn WasmFeatures::to_bits(self : WasmFeatures) -> Int32 {
  let mut bits = 0
  if self.bulk_memory {
    bits = bits | (1 << 0)
  }
  if self.stack_switching {
    bits = bits | (1 << 1)
  }
  if self.gc {
    bits = bits | (1 << 2)
  }
  if self.function_references {
    bits = bits | (1 << 3)
  }
  if self.reference_types {
    bits = bits | (1 << 4)
  }
  if self.simd {
    bits = bits | (1 << 5)
  }
  if self.relaxed_simd {
    bits = bits | (1 << 6)
  }
  if self.multi_memory {
    bits = bits | (1 << 7)
  }
  if self.memory64 {
    bits = bits | (1 << 8)
  }
  if self.custom_page_sizes {
    bits = bits | (1 << 9)
  }
  if self.threads {
    bits = bits | (1 << 10)
  }
  if self.shared_memory {
    bits = bits | (1 << 11)
  }
  if self.exceptions {
    bits = bits | (1 << 12)
  }
  if self.tail_call {
    bits = bits | (1 << 13)
  }
  if self.multi_value {
    bits = bits | (1 << 14)
  }
  if self.extended_const {
    bits = bits | (1 << 15)
  }
  if self.mutable_globals {
    bits = bits | (1 << 16)
  }
  if self.sign_extension {
    bits = bits | (1 << 17)
  }
  if self.saturating_float_to_int {
    bits = bits | (1 << 18)
  }
  bits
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
fn require_feature(enabled : Bool, name : String) -> Unit raise ValidationError {
  if !enabled {
    raise DisabledFeature(name, None)
  }
}

///|
fn WasmFeatures::check_type(
  self : WasmFeatures,
  ty : @types.ValueType,
) -> Unit raise ValidationError {
  match ty {
    I32 | I64 | F32 | F64 => ()
    V128 => require_feature(self.simd, "simd")
    FuncRef | ExternRef =>
      require_feature(self.reference_types, "reference-types")
    RefFunc | RefExtern | RefFuncTyped(_) | RefNullFuncTyped(_) =>
      require_feature(self.function_references, "function-references")
    ExnRef | NullExnRef => require_feature(self.exceptions, "exceptions")
    ContRef
    | RefCont
    | RefContTyped(_)
    | RefNullContTyped(_)
    | NullContRef
    | RefNoCont => require_feature(self.stack_switching, "stack-switching")
    _ => require_feature(self.gc, "gc")
  }
}

///|
fn WasmFeatures::check_instruction(
  self : WasmFeatures,
  op : @types.Instruction,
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
    | ExternConvertAny => require_feature(self.gc, "gc")
    RefTest(t) | RefTestNull(t) | RefCast(t) | RefCastNull(t) => {
      require_feature(self.gc, "gc")
      self.check_type(t)
    }
    BrOnCast(_, a, b) | BrOnCastFail(_, a, b) => {
      require_feature(self.gc, "gc")
      self.check_type(a)
      self.check_type(b)
    }
    RefNull(t) => {
      require_feature(self.reference_types, "reference-types")
      self.check_type(t)
    }
    RefIsNull
    | RefFunc(_)
    | TableGet(_)
    | TableSet(_)
    | TableSize(_)
    | TableGrow(_)
    | TableFill(_) => require_feature(self.reference_types, "reference-types")
    SelectTyped(types) => {
      require_feature(self.reference_types, "reference-types")
      for ty in types {
        self.check_type(ty)
      }
    }
    CallRef(_) | RefAsNonNull | BrOnNull(_) | BrOnNonNull(_) =>
      require_feature(self.function_references, "function-references")
    ReturnCallRef(_) => {
      require_feature(self.function_references, "function-references")
      require_feature(self.tail_call, "tail-call")
    }
    ReturnCall(_) | ReturnCallIndirect(_, _) =>
      require_feature(self.tail_call, "tail-call")
    Throw(_)
    | ThrowRef
    | TryTable(_, _, _)
    | ResumeThrow(_, _, _)
    | ResumeThrowRef(_, _) => require_feature(self.exceptions, "exceptions")
    Atomic(_, _, _, _) => require_feature(self.threads, "threads")
    I32Extend8S | I32Extend16S | I64Extend8S | I64Extend16S | I64Extend32S =>
      require_feature(self.sign_extension, "sign-extension")
    I32TruncSatF32S
    | I32TruncSatF32U
    | I32TruncSatF64S
    | I32TruncSatF64U
    | I64TruncSatF32S
    | I64TruncSatF32U
    | I64TruncSatF64S
    | I64TruncSatF64U =>
      require_feature(self.saturating_float_to_int, "saturating-float-to-int")
    _ => ()
  }
}
