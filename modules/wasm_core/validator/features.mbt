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
/// Disabling a prerequisite also disables proposals that rely on it.
pub fn WasmFeatures::WasmFeatures(
  bulk_memory~ : Bool = true,
  stack_switching~ : Bool = false,
  gc~ : Bool = true,
  function_references~ : Bool = true,
  reference_types~ : Bool = true,
  simd~ : Bool = true,
  relaxed_simd~ : Bool = true,
  multi_memory~ : Bool = true,
  memory64~ : Bool = true,
  custom_page_sizes~ : Bool = true,
  threads~ : Bool = true,
  shared_memory~ : Bool = true,
  exceptions~ : Bool = true,
  tail_call~ : Bool = true,
  multi_value~ : Bool = true,
  extended_const~ : Bool = true,
  mutable_globals~ : Bool = true,
  sign_extension~ : Bool = true,
  saturating_float_to_int~ : Bool = true,
) -> WasmFeatures {
  let function_references = reference_types && function_references
  {
    bulk_memory,
    stack_switching,
    gc: gc && function_references,
    function_references,
    reference_types,
    simd,
    relaxed_simd: relaxed_simd && simd,
    multi_memory,
    memory64,
    custom_page_sizes,
    threads,
    shared_memory,
    exceptions,
    tail_call,
    multi_value,
    extended_const,
    mutable_globals,
    sign_extension,
    saturating_float_to_int,
  }
}

///|
fn require_feature(enabled : Bool, name : String) -> Unit raise ValidationError {
  if !enabled {
    raise TypeMismatch("\{name} support is not enabled")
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
    | RefNoCont => require_feature(self.stack_switching, "stack switching")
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
