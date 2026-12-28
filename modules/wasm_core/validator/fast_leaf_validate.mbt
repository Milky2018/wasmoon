///|
fn pop1_push1(
  stack : OperandStack,
  in_ty : @types.ValueType,
  out_ty : @types.ValueType,
) -> Unit raise ValidationError {
  let len = stack.stack.length()
  if len > stack.base && stack.stack[len - 1] == in_ty {
    stack.stack[len - 1] = out_ty
    return
  }
  stack.pop(in_ty)
  stack.push(out_ty)
}

///|
fn pop2_push1(
  stack : OperandStack,
  in_ty : @types.ValueType,
  out_ty : @types.ValueType,
) -> Unit raise ValidationError {
  let len = stack.stack.length()
  if len - stack.base >= 2 &&
    stack.stack[len - 1] == in_ty &&
    stack.stack[len - 2] == in_ty {
    stack.stack.truncate(len - 1)
    stack.stack[len - 2] = out_ty
    return
  }
  stack.pop(in_ty)
  stack.pop(in_ty)
  stack.push(out_ty)
}

///|
/// Single-pass streaming leaf validation over unboxed `@parser.ScannedFastLeaf`,
/// sharing all non-trivial semantics with `instr_validate.mbt`.
fn validate_fast_leaf(
  ctx : ValidationContext,
  stack : OperandStack,
  leaf : @parser.ScannedFastLeaf,
  mutated_tables : FixedArray[Bool],
  cont_gc_type_mask : FixedArray[Bool],
  uses_cont_gc : Ref[Bool],
  units : Ref[Int64],
) -> Unit raise ValidationError {
  fn check_cont_type(index : Int32) -> Unit {
    if !uses_cont_gc.val &&
      index >= 0 &&
      index < cont_gc_type_mask.length() &&
      cont_gc_type_mask[index] {
      uses_cont_gc.val = true
    }
  }

  match leaf {
    Const64(op, _) =>
      stack.push(
        match op {
          0x42 => I64
          0x43 => F32
          _ => F64
        },
      )
    Mem(op, memidx, align, offset) =>
      validate_scalar_memop(ctx, stack, op, memidx, align, offset)
    RefOp(op, vt) =>
      if op == 0xD0 {
        require_feature(
          ctx.features.reference_types,
          "reference-types",
          used=Some(ctx.used_features),
          bit=FEATURE_BIT_REFERENCE_TYPES,
        )
        ctx.features.check_type(vt, used=Some(ctx.used_features))
        validate_value_type(vt, ctx.types, stack_switching=ctx.stack_switching)
        stack.push(vt)
      } else {
        require_feature(
          ctx.features.gc,
          "gc",
          used=Some(ctx.used_features),
          bit=FEATURE_BIT_GC,
        )
        ctx.features.check_type(vt, used=Some(ctx.used_features))
        ignore(stack.pop_any())
        stack.push(if op == 0xFB14 || op == 0xFB15 { I32 } else { vt })
      }
    Simple(op, a, b) =>
      if op >= 0xFB00 {
        require_feature(
          ctx.features.gc,
          "gc",
          used=Some(ctx.used_features),
          bit=FEATURE_BIT_GC,
        )
        match op {
          0xFB00 => {
            check_cont_type(a)
            validate_struct_new_op(ctx, stack, a)
          }
          0xFB01 => {
            check_cont_type(a)
            validate_struct_new_default_op(ctx, stack, a)
          }
          0xFB02 | 0xFB03 | 0xFB04 => {
            check_cont_type(a)
            validate_struct_get_op(ctx, stack, a, b)
          }
          0xFB05 => {
            check_cont_type(a)
            validate_struct_set_op(ctx, stack, a, b)
          }
          0xFB06 => {
            check_cont_type(a)
            validate_array_new_op(ctx, stack, a)
          }
          0xFB07 => {
            check_cont_type(a)
            validate_array_new_default_op(ctx, stack, a)
          }
          0xFB08 => {
            check_cont_type(a)
            validate_array_new_fixed_op(ctx, stack, a, b)
          }
          0xFB0B | 0xFB0C | 0xFB0D => {
            check_cont_type(a)
            validate_array_get_op(ctx, stack, a)
          }
          0xFB0E => {
            check_cont_type(a)
            validate_array_set_op(ctx, stack, a)
          }
          0xFB0F => pop1_push1(stack, RefNullArray(-1), I32)
          0xFB1A => pop1_push1(stack, ExternRef, AnyRef)
          0xFB1B => pop1_push1(stack, AnyRef, ExternRef)
          0xFB1C => pop1_push1(stack, I32, RefI31)
          _ => pop1_push1(stack, RefNullI31, I32)
        }
      } else {
        match op {
          0x20 => validate_local_get(ctx, stack, a)
          0x21 => validate_local_set(ctx, stack, a)
          0x22 => validate_local_tee(ctx, stack, a)
          0x23 => validate_global_get(ctx, stack, a)
          0x24 => validate_global_set(ctx, stack, a)
          0x41 => stack.push(I32)
          0x45 | 0x67 | 0x68 | 0x69 => pop1_push1(stack, I32, I32)
          0x46
          | 0x47
          | 0x48
          | 0x49
          | 0x4A
          | 0x4B
          | 0x4C
          | 0x4D
          | 0x4E
          | 0x4F
          | 0x6A
          | 0x6B
          | 0x6C
          | 0x6D
          | 0x6E
          | 0x6F
          | 0x70
          | 0x71
          | 0x72
          | 0x73
          | 0x74
          | 0x75
          | 0x76
          | 0x77
          | 0x78 => pop2_push1(stack, I32, I32)
          0x50 | 0xA7 => pop1_push1(stack, I64, I32)
          0x51 | 0x52 | 0x53 | 0x54 | 0x55 | 0x56 | 0x57 | 0x58 | 0x59 | 0x5A =>
            pop2_push1(stack, I64, I32)
          0x79 | 0x7A | 0x7B => pop1_push1(stack, I64, I64)
          0x7C
          | 0x7D
          | 0x7E
          | 0x7F
          | 0x80
          | 0x81
          | 0x82
          | 0x83
          | 0x84
          | 0x85
          | 0x86
          | 0x87
          | 0x88
          | 0x89
          | 0x8A => pop2_push1(stack, I64, I64)
          0x5B | 0x5C | 0x5D | 0x5E | 0x5F | 0x60 => pop2_push1(stack, F32, I32)
          0x8B | 0x8C | 0x8D | 0x8E | 0x8F | 0x90 | 0x91 =>
            pop1_push1(stack, F32, F32)
          0x92 | 0x93 | 0x94 | 0x95 | 0x96 | 0x97 | 0x98 =>
            pop2_push1(stack, F32, F32)
          0x61 | 0x62 | 0x63 | 0x64 | 0x65 | 0x66 => pop2_push1(stack, F64, I32)
          0x99 | 0x9A | 0x9B | 0x9C | 0x9D | 0x9E | 0x9F =>
            pop1_push1(stack, F64, F64)
          0xA0 | 0xA1 | 0xA2 | 0xA3 | 0xA4 | 0xA5 | 0xA6 =>
            pop2_push1(stack, F64, F64)
          0xA8 | 0xA9 | 0xBC => pop1_push1(stack, F32, I32)
          0xAA | 0xAB => pop1_push1(stack, F64, I32)
          0xAC | 0xAD => pop1_push1(stack, I32, I64)
          0xAE | 0xAF => pop1_push1(stack, F32, I64)
          0xB0 | 0xB1 | 0xBD => pop1_push1(stack, F64, I64)
          0xB2 | 0xB3 | 0xBE => pop1_push1(stack, I32, F32)
          0xB4 | 0xB5 => pop1_push1(stack, I64, F32)
          0xB6 => pop1_push1(stack, F64, F32)
          0xB7 | 0xB8 => pop1_push1(stack, I32, F64)
          0xB9 | 0xBA | 0xBF => pop1_push1(stack, I64, F64)
          0xBB => pop1_push1(stack, F32, F64)
          0xC0 | 0xC1 => {
            require_feature(
              ctx.features.sign_extension,
              "sign-extension",
              used=Some(ctx.used_features),
              bit=FEATURE_BIT_SIGN_EXTENSION,
            )
            pop1_push1(stack, I32, I32)
          }
          0xC2 | 0xC3 | 0xC4 => {
            require_feature(
              ctx.features.sign_extension,
              "sign-extension",
              used=Some(ctx.used_features),
              bit=FEATURE_BIT_SIGN_EXTENSION,
            )
            pop1_push1(stack, I64, I64)
          }
          0x00 => stack.set_polymorphic()
          0x01 => ()
          0x0C => validate_br_op(ctx, stack, a)
          0x0D => validate_br_if_op(ctx, stack, a)
          0x0F => validate_return_op(ctx, stack)
          0x10 => validate_call_direct(ctx, stack, a, None)
          0x11 =>
            validate_call_indirect_op(ctx, stack, a, b, "call_indirect", false)
          0x12 => {
            require_feature(
              ctx.features.tail_call,
              "tail-call",
              used=Some(ctx.used_features),
              bit=FEATURE_BIT_TAIL_CALL,
            )
            validate_call_direct(ctx, stack, a, Some("return_call"))
          }
          0x13 => {
            require_feature(
              ctx.features.tail_call,
              "tail-call",
              used=Some(ctx.used_features),
              bit=FEATURE_BIT_TAIL_CALL,
            )
            validate_call_indirect_op(
              ctx, stack, a, b, "return_call_indirect", true,
            )
          }
          0x14 => {
            require_feature(
              ctx.features.function_references,
              "function-references",
              used=Some(ctx.used_features),
              bit=FEATURE_BIT_FUNCTION_REFERENCES,
            )
            validate_call_ref_op(ctx, stack, a, None)
          }
          0x15 => {
            require_feature(
              ctx.features.function_references,
              "function-references",
              used=Some(ctx.used_features),
              bit=FEATURE_BIT_FUNCTION_REFERENCES,
            )
            require_feature(
              ctx.features.tail_call,
              "tail-call",
              used=Some(ctx.used_features),
              bit=FEATURE_BIT_TAIL_CALL,
            )
            validate_call_ref_op(ctx, stack, a, Some("return_call_ref"))
          }
          0x1A => stack.pop_any() |> ignore
          0x1B => validate_untyped_select(stack)
          0x3F => validate_memory_size_or_grow(ctx, stack, a, false)
          0x40 => validate_memory_size_or_grow(ctx, stack, a, true)
          0xD1 => {
            require_feature(
              ctx.features.reference_types,
              "reference-types",
              used=Some(ctx.used_features),
              bit=FEATURE_BIT_REFERENCE_TYPES,
            )
            stack.pop_any() |> ignore
            stack.push(I32)
          }
          0xD2 => {
            require_feature(
              ctx.features.reference_types,
              "reference-types",
              used=Some(ctx.used_features),
              bit=FEATURE_BIT_REFERENCE_TYPES,
            )
            validate_ref_func_op(ctx, stack, a)
          }
          0xD3 => {
            require_feature(
              ctx.features.gc,
              "gc",
              used=Some(ctx.used_features),
              bit=FEATURE_BIT_GC,
            )
            validate_ref_eq_op(stack)
          }
          0xD4 => {
            require_feature(
              ctx.features.function_references,
              "function-references",
              used=Some(ctx.used_features),
              bit=FEATURE_BIT_FUNCTION_REFERENCES,
            )
            let nullable_ref = stack.pop_ref_any()
            stack.push(to_non_nullable_ref_type(nullable_ref))
          }
          0xD5 => {
            require_feature(
              ctx.features.function_references,
              "function-references",
              used=Some(ctx.used_features),
              bit=FEATURE_BIT_FUNCTION_REFERENCES,
            )
            validate_br_on_null_op(ctx, stack, a)
          }
          0xD6 => {
            require_feature(
              ctx.features.function_references,
              "function-references",
              used=Some(ctx.used_features),
              bit=FEATURE_BIT_FUNCTION_REFERENCES,
            )
            validate_br_on_non_null_op(ctx, stack, a)
          }
          _ => abort("unhandled ScannedFastLeaf::Simple opcode")
        }
      }
    Fallback(instr) => {
      match instr {
        BrTable(labels, _) => units.val += labels.length().to_int64()
        SelectTyped(types) => units.val += types.length().to_int64()
        Resume(_, handlers)
        | ResumeThrow(_, _, handlers)
        | ResumeThrowRef(_, handlers) =>
          units.val += handlers.length().to_int64()
        TableSet(t)
        | TableGrow(t)
        | TableFill(t)
        | TableInit(t, _)
        | TableCopy(t, _) =>
          if t >= 0 && t < mutated_tables.length() {
            mutated_tables[t] = true
          }
        ArrayNewData(idx, _)
        | ArrayNewElem(idx, _)
        | ArrayFill(idx)
        | ArrayInitData(idx, _)
        | ArrayInitElem(idx, _) => check_cont_type(idx)
        ArrayCopy(dst, src) => {
          check_cont_type(dst)
          check_cont_type(src)
        }
        _ => ()
      }
      ctx.features.check_instruction(instr, used=Some(ctx.used_features))
      validate_leaf_instr(ctx, stack, instr)
    }
  }
}
