///|
#derive(Debug)
pub suberror AArch64LowerError {
  UnsupportedOperation(
    block_index~ : Int32,
    instruction_index~ : Int32,
    operation~ : @lowering.Operation,
  )
  UnsupportedAbi(message~ : String)
  BuildFailure(cause~ : @vcode.VCodeBuildError)
  InvalidTarget(cause~ : TargetVCodeVerifyError)
}

///|
pub impl Show for AArch64LowerError with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
fn gpr_width(ty : @native.ValueType) -> GprWidth? {
  match ty {
    I32 => Some(W32)
    I64 => Some(W64)
    _ => None
  }
}

///|
fn optional_gpr_width(ty : @native.ValueType?) -> GprWidth? {
  match ty {
    Some(ty) => gpr_width(ty)
    None => None
  }
}

///|
fn scalar_access_width(ty : @native.ValueType) -> @native.AccessWidth? {
  match ty {
    I32 | F32 => Some(W32)
    I64 | Ptr64 | GcRef64 | F64 => Some(W64)
    V128 => None
  }
}

///|
fn lower_binary(operation : @lowering.IntBinaryOp) -> AArch64IntBinary? {
  match operation {
    Add => Some(Add)
    Sub => Some(Sub)
    Mul => Some(Mul)
    And => Some(And)
    Or => Some(Orr)
    Xor => Some(Eor)
    ShiftLeft
    | SignedShiftRight
    | UnsignedShiftRight
    | RotateLeft
    | RotateRight
    | SignedDiv
    | UnsignedDiv
    | SignedRem
    | UnsignedRem => None
  }
}

///|
fn lower_shift(operation : @lowering.IntBinaryOp) -> AArch64Shift? {
  match operation {
    ShiftLeft => Some(Lsl)
    SignedShiftRight => Some(Asr)
    UnsignedShiftRight => Some(Lsr)
    RotateRight => Some(Ror)
    Add
    | Sub
    | Mul
    | SignedDiv
    | UnsignedDiv
    | SignedRem
    | UnsignedRem
    | And
    | Or
    | Xor
    | RotateLeft => None
  }
}

///|
fn lower_conversion(conversion : @lowering.ConversionOp) -> AArch64Conversion? {
  match conversion {
    I32WrapI64 => Some(WrapI64ToI32)
    I64ExtendI32(signedness) => Some(ExtendI32ToI64(signedness))
    SignExtend(I32, W8) => Some(SignExtend(I32, W8))
    SignExtend(I32, W16) => Some(SignExtend(I32, W16))
    SignExtend(I64, W8) => Some(SignExtend(I64, W8))
    SignExtend(I64, W16) => Some(SignExtend(I64, W16))
    SignExtend(I64, W32) => Some(SignExtend(I64, W32))
    F32DemoteF64 => Some(DemoteF64ToF32)
    F64PromoteF32 => Some(PromoteF32ToF64)
    Bitcast(from, to) => Some(Bitcast(from, to))
    IntToFloat(from, to, signedness) => Some(IntToFloat(from, to, signedness))
    FloatToInt(_, _, _, _) | SignExtend(_, _) => None
  }
}

///|
fn append_body(
  builder : @vcode.CheckedBuilder[AArch64Inst],
  block : @vcode.Block,
  instruction : AArch64Inst,
  inputs : Array[@vcode.Input],
  outputs : Array[@vcode.Output],
  metadata : @vcode.InstructionMetadata,
) -> ArrayView[@vcode.Value] raise AArch64LowerError {
  builder.append_body_results(block, instruction, inputs, outputs, [], metadata) catch {
    error => raise BuildFailure(cause=error)
  }
}

///|
fn append_unconstrained_body(
  builder : @vcode.CheckedBuilder[AArch64Inst],
  block : @vcode.Block,
  instruction : AArch64Inst,
  inputs : Array[@vcode.Value],
  output_types : Array[@native.ValueType],
  metadata : @vcode.InstructionMetadata,
) -> ArrayView[@vcode.Value] raise AArch64LowerError {
  builder.append_unconstrained_results(
    block, instruction, inputs, output_types, metadata,
  ) catch {
    error => raise BuildFailure(cause=error)
  }
}

///|
fn lower_call_results(
  builder : @vcode.CheckedBuilder[AArch64Inst],
  block : @vcode.Block,
  result_types : Array[@native.ValueType],
  locations : ArrayView[CallResultLocation],
  metadata : @vcode.InstructionMetadata,
) -> Array[@vcode.Value] raise AArch64LowerError {
  @vcode.materialize_call_results(
    builder,
    block,
    result_types,
    locations,
    metadata.live_gc_roots,
    (ty, reg) => IncomingCallResult(ty, reg),
    (ty, offset) => IncomingCallAreaResult(ty, offset),
    KeepAlive(GcRef64),
    is_allocatable,
  ) catch {
    error => raise BuildFailure(cause=error)
  }
}

///|
fn lower_call(
  context : LoweringContext,
  builder : @vcode.CheckedBuilder[AArch64Inst],
  block : @vcode.Block,
  call : @native.NativeCall,
  operands : Array[@vcode.Value],
  result_types : Array[@native.ValueType],
  metadata : @vcode.InstructionMetadata,
  preserve_live_for~ : @native.ExternalSymbol? = None,
) -> Array[@vcode.Value] raise AArch64LowerError {
  if call.callee is StackExchange(resuming~) {
    if call.protocol != Platform ||
      !(call.signature.params is [Ptr64]) ||
      !result_types.is_empty() ||
      call.behavior != @native.CallBehavior::conservative() {
      raise UnsupportedAbi(message="invalid context exchange")
    }
    ignore(
      builder.append_body(
        block,
        StackExchange(resuming~),
        [@vcode.Input::any(operands[0])],
        [],
        stack_switch_clobbers(),
        metadata,
      ) catch {
        error => raise BuildFailure(cause=error)
      },
    )
    return lower_call_results(builder, block, result_types, [], metadata)
  }
  let (instruction, inputs, clobbers, locations) : (
    AArch64Inst,
    Array[@vcode.Input],
    Array[@vcode.PhysicalReg],
    ArrayView[CallResultLocation],
  ) = match call.protocol {
    Platform => {
      if result_types.length() > 1 {
        raise UnsupportedAbi(
          message="platform calls support at most one direct result",
        )
      }
      let target = match call.callee {
        External(symbol) => symbol
        StackSwitch(symbol, finish) => {
          if call.behavior != @native.CallBehavior::conservative() ||
            !(call.signature.results is ([] | [I32])) ||
            symbol.name.is_empty() ||
            finish.name.is_empty() {
            raise UnsupportedAbi(message="invalid stack switch contract")
          }
          symbol
        }
        _ =>
          raise UnsupportedAbi(
            message="platform calls require a direct external symbol",
          )
      }
      let operands = builder.materialize_abi_words(
        block,
        operands,
        call.signature.params,
        ty => Move(ty),
      ) catch {
        error => raise BuildFailure(cause=error)
      }
      if call.callee is External(_) &&
        preserve_live_for == Some(target) &&
        !call.behavior.returns_twice &&
        call.signature.params is [Ptr64] &&
        call.signature.results.is_empty() &&
        metadata.live_gc_roots.is_empty() &&
        metadata.stack_map is None {
        (
          PreserveLiveCall(target),
          [@vcode.Input::any(operands[0]).with_preference(int_physical(0))],
          preserving_call_clobbers,
          [],
        )
      } else {
        let inputs = @vcode.call_argument_inputs(
          operands,
          platform_call_layout(call.signature.params).arguments,
          is_allocatable,
        )
        let instruction = if call.callee is StackSwitch(_, finish) {
          StackSwitchCall(target, finish, call.signature)
        } else if call.behavior.returns_twice {
          ReturnsTwicePlatformCall(target, call.signature)
        } else {
          PlatformCall(target, call.signature)
        }
        (
          instruction,
          inputs,
          if instruction is StackSwitchCall(_, _, _) {
            stack_switch_clobbers()
          } else {
            platform_call_clobbers()
          },
          platform_result_registers(call.signature.results).map(reg => {
            CallResultRegister(reg)
          }),
        )
      }
    }
    Internal => {
      if call.behavior.returns_twice {
        raise UnsupportedAbi(
          message="returns-twice internal calls are not supported",
        )
      }
      let target = match call.callee {
        Internal(symbol) => Some(symbol)
        Indirect => None
        External(_) | StackSwitch(_, _) | StackExchange(_) =>
          raise UnsupportedAbi(
            message="internal calls require a code symbol or function pointer",
          )
      }
      let operands = builder.materialize_abi_words(
        block,
        operands,
        call.signature.params,
        ty => Move(ty),
        operand_start=if target is None { 1 } else { 0 },
      ) catch {
        error => raise BuildFailure(cause=error)
      }
      let plan = context.internal_abi.call_plan(call.signature) catch {
        error => raise UnsupportedAbi(message=error.to_string())
      }
      let instruction = match target {
        Some(target) => InternalCall(target, call.signature, plan)
        None => InternalCallIndirect(call.signature, plan)
      }
      let inputs = match target {
        Some(_) =>
          @vcode.call_argument_inputs(operands, plan.arguments, is_allocatable)
        None =>
          [
            @vcode.Input::any_location(operands[0]),
            ..@vcode.call_argument_inputs(
              operands[1:].to_owned(),
              plan.arguments,
              is_allocatable,
            ),
          ]
      }
      (instruction, inputs, platform_call_clobbers(), plan.results)
    }
  }
  ignore(
    builder.append_body(block, instruction, inputs, [], clobbers, metadata) catch {
      error => raise BuildFailure(cause=error)
    },
  )
  lower_call_results(builder, block, result_types, locations, metadata)
}

///|
fn set_terminator(
  builder : @vcode.CheckedBuilder[AArch64Inst],
  block : @vcode.Block,
  instruction : AArch64Inst,
  inputs : Array[@vcode.Input],
  successors : Array[@vcode.Edge],
  metadata : @vcode.InstructionMetadata,
  clobbers~ : Array[@vcode.PhysicalReg] = [],
) -> Unit raise AArch64LowerError {
  (builder.set_terminator(
    block, instruction, inputs, successors, clobbers, metadata,
  )
  |> ignore) catch {
    error => raise BuildFailure(cause=error)
  }
}

///|
priv struct ConstructedFunction {
  function : @vcode.Function[AArch64Inst]
}

///|
fn validate_constructed(
  constructed : ConstructedFunction,
  on_event : (@vcode.TargetCompileEvent) -> Unit,
) -> Unit raise AArch64LowerError {
  on_event(TargetValidationStarted)
  on_event(TargetCommonValidationStarted)
  @vcode.verify_selected(constructed.function) catch {
    error => raise InvalidTarget(cause=CommonFailure(cause=error))
  }
  on_event(TargetIsaValidationStarted)
  verify_target_vcode(constructed.function) catch {
    error => raise InvalidTarget(cause=error)
  }
}

///|
/// Opaque evidence that direct AArch64 selection and VCode validation completed.
struct SelectedFunction {
  constructed : ConstructedFunction
}

///|
/// Select and validate AArch64 VCode for immediate target compilation.
