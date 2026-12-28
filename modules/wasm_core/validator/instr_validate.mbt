///|
#inline
fn validate_local_get(
  ctx : ValidationContext,
  stack : OperandStack,
  idx : Int32,
) -> Unit raise ValidationError {
  if idx < 0 || idx >= ctx.locals.length() {
    raise InvalidLocalIndex(idx)
  }
  if idx < ctx.local_init.length() && !ctx.local_init[idx] {
    raise UninitializedLocal(idx)
  }
  stack.push(ctx.locals[idx])
}

///|
#inline
fn validate_local_set(
  ctx : ValidationContext,
  stack : OperandStack,
  idx : Int32,
) -> Unit raise ValidationError {
  if idx < 0 || idx >= ctx.locals.length() {
    raise InvalidLocalIndex(idx)
  }
  stack.pop(ctx.locals[idx])
  if idx < ctx.local_init.length() && !ctx.local_init[idx] {
    ctx.local_init[idx] = true
    ctx.local_init_undo.push(idx)
  }
}

///|
#inline
fn validate_local_tee(
  ctx : ValidationContext,
  stack : OperandStack,
  idx : Int32,
) -> Unit raise ValidationError {
  if idx < 0 || idx >= ctx.locals.length() {
    raise InvalidLocalIndex(idx)
  }
  stack.pop(ctx.locals[idx])
  stack.push(ctx.locals[idx])
  if idx < ctx.local_init.length() && !ctx.local_init[idx] {
    ctx.local_init[idx] = true
    ctx.local_init_undo.push(idx)
  }
}

///|
#inline
fn validate_global_get(
  ctx : ValidationContext,
  stack : OperandStack,
  idx : Int32,
) -> Unit raise ValidationError {
  if idx < 0 || idx >= ctx.globals.length() {
    raise InvalidGlobalIndex(idx)
  }
  stack.push(ctx.globals[idx].value_type)
}

///|
#inline
fn validate_global_set(
  ctx : ValidationContext,
  stack : OperandStack,
  idx : Int32,
) -> Unit raise ValidationError {
  if idx < 0 || idx >= ctx.globals.length() {
    raise InvalidGlobalIndex(idx)
  }
  if !ctx.globals[idx].mutable {
    raise TypeMismatch("cannot set immutable global")
  }
  stack.pop(ctx.globals[idx].value_type)
}

///|
fn scalar_memop_name(opcode : Int32) -> String {
  match opcode {
    0x28 => "i32.load"
    0x29 => "i64.load"
    0x2A => "f32.load"
    0x2B => "f64.load"
    0x2C | 0x2D => "i32.load8"
    0x2E | 0x2F => "i32.load16"
    0x30 | 0x31 => "i64.load8"
    0x32 | 0x33 => "i64.load16"
    0x34 | 0x35 => "i64.load32"
    0x36 => "i32.store"
    0x37 => "i64.store"
    0x38 => "f32.store"
    0x39 => "f64.store"
    0x3A => "i32.store8"
    0x3B => "i32.store16"
    0x3C => "i64.store8"
    0x3D => "i64.store16"
    _ => "i64.store32"
  }
}

///|
/// Shared scalar load/store validation across opcodes `0x28..=0x3E`.
fn validate_scalar_memop(
  ctx : ValidationContext,
  stack : OperandStack,
  opcode : Int32,
  memidx : Int32,
  align : Int32,
  offset : Int64,
) -> Unit raise ValidationError {
  let mem = ctx.memory_type(memidx)
  validate_mem_offset(mem, offset)
  let addr_ty = mem.addr_type()
  let (max_align, val_ty, is_store) = match opcode {
    0x28 => (2, @types.ValueType::I32, false)
    0x29 => (3, I64, false)
    0x2A => (2, F32, false)
    0x2B => (3, F64, false)
    0x2C | 0x2D => (0, I32, false)
    0x2E | 0x2F => (1, I32, false)
    0x30 | 0x31 => (0, I64, false)
    0x32 | 0x33 => (1, I64, false)
    0x34 | 0x35 => (2, I64, false)
    0x36 => (2, I32, true)
    0x37 => (3, I64, true)
    0x38 => (2, F32, true)
    0x39 => (3, F64, true)
    0x3A => (0, I32, true)
    0x3B => (1, I32, true)
    0x3C => (0, I64, true)
    0x3D => (1, I64, true)
    _ => (2, I64, true)
  }
  if align < 0 || align > max_align {
    validate_memory_alignment(align, max_align, scalar_memop_name(opcode))
  }
  if is_store {
    stack.pop(val_ty)
    stack.pop(addr_ty)
  } else {
    stack.pop(addr_ty)
    stack.push(val_ty)
  }
}

///|
#inline
fn validate_memory_size_or_grow(
  ctx : ValidationContext,
  stack : OperandStack,
  memidx : Int32,
  is_grow : Bool,
) -> Unit raise ValidationError {
  if memidx < 0 || memidx >= ctx.mems.length() {
    raise InvalidMemoryIndex(memidx)
  }
  let addr_type = ctx.mems[memidx].addr_type()
  if is_grow {
    stack.pop(addr_type)
  }
  stack.push(addr_type)
}

///|
#inline
fn validate_untyped_select(stack : OperandStack) -> Unit raise ValidationError {
  stack.pop(I32)
  let t2_opt = stack.pop_any_or_unknown()
  let t1_opt = stack.pop_any_or_unknown()
  let selected_type = match (t1_opt, t2_opt) {
    (Known(t1), Known(t2)) => {
      if t1 != t2 {
        raise TypeMismatch(
          "select operands must have same type: \{t1} vs \{t2}",
        )
      }
      if is_ref_type(t1) {
        raise TypeMismatch(
          "type mismatch: select with reference type requires explicit type annotation",
        )
      }
      t1
    }
    (Known(t1), Unknown) => t1
    (Unknown, Known(t2)) => t2
    (Unknown, Unknown) => I32
  }
  stack.push(selected_type)
}

///|
#inline
fn finish_call_signature(
  ctx : ValidationContext,
  stack : OperandStack,
  func_type : @types.FuncType,
  tail_op_name : String?,
) -> Unit raise ValidationError {
  let num_params = func_type.params.length()
  for offset in 0..<num_params {
    stack.pop(func_type.params[num_params - 1 - offset])
  }
  match tail_op_name {
    None =>
      for result in func_type.results[:] {
        stack.push(result)
      }
    Some(name) => {
      for i = 0; i < func_type.results.length(); i = i + 1 {
        if i >= ctx.returns.length() ||
          !ctx.subtyping_ctx.value_type_subtype(
            func_type.results[i],
            ctx.returns[i],
          ) {
          raise TypeMismatch("\{name} result type mismatch")
        }
      }
      if func_type.results.length() != ctx.returns.length() {
        raise TypeMismatch("\{name} result count mismatch")
      }
      stack.set_polymorphic()
    }
  }
}

///|
#inline
fn validate_call_direct(
  ctx : ValidationContext,
  stack : OperandStack,
  func_idx : Int32,
  tail_op_name : String?,
) -> Unit raise ValidationError {
  if func_idx < 0 || func_idx >= ctx.funcs.length() {
    raise InvalidFunctionIndex(func_idx)
  }
  let func_type = ctx.get_func_type(ctx.funcs[func_idx])
  finish_call_signature(ctx, stack, func_type, tail_op_name)
}

///|
#inline
fn validate_call_indirect_op(
  ctx : ValidationContext,
  stack : OperandStack,
  type_idx : Int32,
  table_idx : Int32,
  op_name : String,
  is_tail : Bool,
) -> Unit raise ValidationError {
  if table_idx < 0 || table_idx >= ctx.tables.length() {
    raise InvalidTableIndex(table_idx)
  }
  let table = ctx.tables[table_idx]
  if !ctx.subtyping_ctx.value_type_subtype(table.elem_type, FuncRef) {
    raise TypeMismatch(
      "\{op_name} requires funcref table, got \{table.elem_type}",
    )
  }
  if type_idx < 0 || type_idx >= ctx.types.length() {
    raise InvalidTypeIndex(type_idx)
  }
  stack.pop(if table.is_table64 { I64 } else { I32 })
  let func_type = ctx.get_func_type(type_idx)
  finish_call_signature(
    ctx,
    stack,
    func_type,
    if is_tail {
      Some(op_name)
    } else {
      None
    },
  )
}

///|
#inline
fn validate_call_ref_op(
  ctx : ValidationContext,
  stack : OperandStack,
  type_idx : Int32,
  tail_op_name : String?,
) -> Unit raise ValidationError {
  if type_idx < 0 || type_idx >= ctx.types.length() {
    raise InvalidTypeIndex(type_idx)
  }
  let func_type = ctx.get_func_type(type_idx)
  stack.pop(RefNullFuncTyped(type_idx))
  finish_call_signature(ctx, stack, func_type, tail_op_name)
}

///|
#inline
fn validate_br_op(
  ctx : ValidationContext,
  stack : OperandStack,
  label_idx : Int32,
) -> Unit raise ValidationError {
  let branch_types = ctx.resolve_label_types(label_idx)
  branch_types.pop_all(ctx, stack)
  stack.set_polymorphic()
}

///|
#inline
fn validate_br_if_op(
  ctx : ValidationContext,
  stack : OperandStack,
  label_idx : Int32,
) -> Unit raise ValidationError {
  stack.pop(I32)
  let branch_types = ctx.resolve_label_types(label_idx)
  branch_types.pop_all(ctx, stack)
  branch_types.push_all(ctx, stack)
}

///|
#inline
fn validate_return_op(
  ctx : ValidationContext,
  stack : OperandStack,
) -> Unit raise ValidationError {
  for i = ctx.returns.length() - 1; i >= 0; i = i - 1 {
    stack.pop(ctx.returns[i])
  }
  stack.set_polymorphic()
}

///|
#inline
fn validate_ref_func_op(
  ctx : ValidationContext,
  stack : OperandStack,
  func_idx : Int32,
) -> Unit raise ValidationError {
  if func_idx < 0 || func_idx >= ctx.funcs.length() {
    raise InvalidFunctionIndex(func_idx)
  }
  if !ctx.declared_funcs.contains(func_idx) {
    raise UndeclaredFunctionReference(func_idx)
  }
  stack.push(RefFuncTyped(ctx.funcs[func_idx]))
}

///|
#inline
fn validate_ref_eq_op(stack : OperandStack) -> Unit raise ValidationError {
  let val2 = stack.pop_any()
  let val1 = stack.pop_any()
  if !is_subtype_of_eqref(val1) {
    raise TypeMismatch("ref.eq operand must be subtype of eqref, got \{val1}")
  }
  if !is_subtype_of_eqref(val2) {
    raise TypeMismatch("ref.eq operand must be subtype of eqref, got \{val2}")
  }
  stack.push(I32)
}

///|
#inline
fn validate_br_on_null_op(
  ctx : ValidationContext,
  stack : OperandStack,
  label_idx : Int32,
) -> Unit raise ValidationError {
  let branch_types = ctx.resolve_label_types(label_idx)
  let nullable_ref = stack.pop_ref_any()
  branch_types.pop_all(ctx, stack)
  branch_types.push_all(ctx, stack)
  stack.push(to_non_nullable_ref_type(nullable_ref))
}

///|
#inline
fn validate_br_on_non_null_op(
  ctx : ValidationContext,
  stack : OperandStack,
  label_idx : Int32,
) -> Unit raise ValidationError {
  let branch_types = ctx.resolve_label_types(label_idx)
  let branch_len = branch_types.length(ctx)
  if branch_len == 0 {
    raise TypeMismatch("br_on_non_null target must carry a reference value")
  }
  let branch_ref = branch_types.at(ctx, branch_len - 1)
  let expected_nullable_ref = to_nullable_ref_type(branch_ref)
  let actual_ref = stack.pop_ref_any()
  if !is_type_subtype(actual_ref, expected_nullable_ref) {
    raise TypeMismatch(
      "br_on_non_null operand type \{actual_ref} not subtype of \{expected_nullable_ref}",
    )
  }
  branch_types.pop_prefix(ctx, stack)
  branch_types.push_prefix(ctx, stack)
}

///|
#inline
fn validate_struct_new_op(
  ctx : ValidationContext,
  stack : OperandStack,
  type_idx : Int32,
) -> Unit raise ValidationError {
  let struct_type = ctx.get_struct_type(type_idx)
  for i = struct_type.fields.length() - 1; i >= 0; i = i - 1 {
    stack.pop(storage_type_to_value_type(struct_type.fields[i].storage_type))
  }
  stack.push(RefStruct(type_idx))
}

///|
#inline
fn validate_struct_new_default_op(
  ctx : ValidationContext,
  stack : OperandStack,
  type_idx : Int32,
) -> Unit raise ValidationError {
  ignore(ctx.get_struct_type(type_idx))
  stack.push(RefStruct(type_idx))
}

///|
#inline
fn validate_struct_get_op(
  ctx : ValidationContext,
  stack : OperandStack,
  type_idx : Int32,
  field_idx : Int32,
) -> Unit raise ValidationError {
  let struct_type = ctx.get_struct_type(type_idx)
  stack.pop(RefNullStruct(type_idx))
  stack.push(
    storage_type_to_value_type(struct_type.fields[field_idx].storage_type),
  )
}

///|
#inline
fn validate_struct_set_op(
  ctx : ValidationContext,
  stack : OperandStack,
  type_idx : Int32,
  field_idx : Int32,
) -> Unit raise ValidationError {
  let struct_type = ctx.get_struct_type(type_idx)
  let field = struct_type.fields[field_idx]
  if !field.mutable {
    raise TypeMismatch("struct.set on immutable field")
  }
  stack.pop(storage_type_to_value_type(field.storage_type))
  stack.pop(RefNullStruct(type_idx))
}

///|
#inline
fn validate_array_new_op(
  ctx : ValidationContext,
  stack : OperandStack,
  type_idx : Int32,
) -> Unit raise ValidationError {
  let array_type = ctx.get_array_type(type_idx)
  stack.pop(I32)
  stack.pop(storage_type_to_value_type(array_type.element.storage_type))
  stack.push(RefArray(type_idx))
}

///|
#inline
fn validate_array_new_default_op(
  ctx : ValidationContext,
  stack : OperandStack,
  type_idx : Int32,
) -> Unit raise ValidationError {
  ignore(ctx.get_array_type(type_idx))
  stack.pop(I32)
  stack.push(RefArray(type_idx))
}

///|
#inline
fn validate_array_new_fixed_op(
  ctx : ValidationContext,
  stack : OperandStack,
  type_idx : Int32,
  len : Int32,
) -> Unit raise ValidationError {
  if len < 0 {
    raise TypeMismatch(
      "array.new_fixed element count exceeds supported stack size",
    )
  }
  let array_type = ctx.get_array_type(type_idx)
  let elem_type = storage_type_to_value_type(array_type.element.storage_type)
  for _ in 0..<len {
    stack.pop(elem_type)
  }
  stack.push(RefArray(type_idx))
}

///|
#inline
fn validate_array_get_op(
  ctx : ValidationContext,
  stack : OperandStack,
  type_idx : Int32,
) -> Unit raise ValidationError {
  let array_type = ctx.get_array_type(type_idx)
  stack.pop(I32)
  stack.pop(RefNullArray(type_idx))
  stack.push(storage_type_to_value_type(array_type.element.storage_type))
}

///|
#inline
fn validate_array_set_op(
  ctx : ValidationContext,
  stack : OperandStack,
  type_idx : Int32,
) -> Unit raise ValidationError {
  let array_type = ctx.get_array_type(type_idx)
  if !array_type.element.mutable {
    raise TypeMismatch("array.set on immutable array")
  }
  stack.pop(storage_type_to_value_type(array_type.element.storage_type))
  stack.pop(I32)
  stack.pop(RefNullArray(type_idx))
}

///|
/// Validate a single instruction
fn validate_leaf_instr(
  ctx : ValidationContext,
  stack : OperandStack,
  instr : @types.Instruction,
) -> Unit raise ValidationError {
  if validate_continuation_instruction(ctx, stack, instr) {
    return
  }
  match instr {
    MemoryInit(_, _)
    | DataDrop(_)
    | MemoryCopy(_, _)
    | MemoryFill(_)
    | TableInit(_, _)
    | ElemDrop(_)
    | TableCopy(_, _) =>
      require_feature(
        ctx.bulk_memory,
        "bulk-memory",
        used=Some(ctx.used_features),
        bit=FEATURE_BIT_BULK_MEMORY,
      )
    _ => ()
  }
  match instr {
    // Constants
    I32Const(_) => stack.push(I32)
    I64Const(_) => stack.push(I64)
    F32Const(_) => stack.push(F32)
    F64Const(_) => stack.push(F64)

    // Local & Global operations
    LocalGet(idx) => validate_local_get(ctx, stack, idx)
    LocalSet(idx) => validate_local_set(ctx, stack, idx)
    LocalTee(idx) => validate_local_tee(ctx, stack, idx)
    GlobalGet(idx) => validate_global_get(ctx, stack, idx)
    GlobalSet(idx) => validate_global_set(ctx, stack, idx)

    // Numeric unary, binary, comparison, and conversion operations
    I32Add
    | I32Sub
    | I32Mul
    | I32DivS
    | I32DivU
    | I32RemS
    | I32RemU
    | I32And
    | I32Or
    | I32Xor
    | I32Shl
    | I32ShrS
    | I32ShrU
    | I32Rotl
    | I32Rotr
    | I32Eq
    | I32Ne
    | I32LtS
    | I32LtU
    | I32GtS
    | I32GtU
    | I32LeS
    | I32LeU
    | I32GeS
    | I32GeU => pop2_push1(stack, I32, I32)
    I32Eqz | I32Clz | I32Ctz | I32Popcnt | I32Extend8S | I32Extend16S =>
      pop1_push1(stack, I32, I32)
    I64Add128 | I64Sub128 => {
      stack.pop(I64)
      stack.pop(I64)
      stack.pop(I64)
      stack.pop(I64)
      stack.push(I64)
      stack.push(I64)
    }
    I64MulWideS | I64MulWideU => {
      stack.pop(I64)
      stack.pop(I64)
      stack.push(I64)
      stack.push(I64)
    }
    I64Add
    | I64Sub
    | I64Mul
    | I64DivS
    | I64DivU
    | I64RemS
    | I64RemU
    | I64And
    | I64Or
    | I64Xor
    | I64Shl
    | I64ShrS
    | I64ShrU
    | I64Rotl
    | I64Rotr => pop2_push1(stack, I64, I64)
    I64Eq
    | I64Ne
    | I64LtS
    | I64LtU
    | I64GtS
    | I64GtU
    | I64LeS
    | I64LeU
    | I64GeS
    | I64GeU => pop2_push1(stack, I64, I32)
    I64Eqz | I32WrapI64 => pop1_push1(stack, I64, I32)
    I64Clz | I64Ctz | I64Popcnt | I64Extend8S | I64Extend16S | I64Extend32S =>
      pop1_push1(stack, I64, I64)
    F32Add | F32Sub | F32Mul | F32Div | F32Min | F32Max | F32Copysign =>
      pop2_push1(stack, F32, F32)
    F32Eq | F32Ne | F32Lt | F32Gt | F32Le | F32Ge => pop2_push1(stack, F32, I32)
    F32Abs | F32Neg | F32Ceil | F32Floor | F32Trunc | F32Nearest | F32Sqrt =>
      pop1_push1(stack, F32, F32)
    F64Add | F64Sub | F64Mul | F64Div | F64Min | F64Max | F64Copysign =>
      pop2_push1(stack, F64, F64)
    F64Eq | F64Ne | F64Lt | F64Gt | F64Le | F64Ge => pop2_push1(stack, F64, I32)
    F64Abs | F64Neg | F64Ceil | F64Floor | F64Trunc | F64Nearest | F64Sqrt =>
      pop1_push1(stack, F64, F64)
    I64ExtendI32S | I64ExtendI32U => pop1_push1(stack, I32, I64)
    I32TruncF32S
    | I32TruncF32U
    | I32TruncSatF32S
    | I32TruncSatF32U
    | I32ReinterpretF32 => pop1_push1(stack, F32, I32)
    I32TruncF64S | I32TruncF64U | I32TruncSatF64S | I32TruncSatF64U =>
      pop1_push1(stack, F64, I32)
    I64TruncF32S | I64TruncF32U | I64TruncSatF32S | I64TruncSatF32U =>
      pop1_push1(stack, F32, I64)
    I64TruncF64S
    | I64TruncF64U
    | I64TruncSatF64S
    | I64TruncSatF64U
    | I64ReinterpretF64 => pop1_push1(stack, F64, I64)
    F32ConvertI32S | F32ConvertI32U | F32ReinterpretI32 =>
      pop1_push1(stack, I32, F32)
    F32ConvertI64S | F32ConvertI64U => pop1_push1(stack, I64, F32)
    F64ConvertI32S | F64ConvertI32U => pop1_push1(stack, I32, F64)
    F64ConvertI64S | F64ConvertI64U | F64ReinterpretI64 =>
      pop1_push1(stack, I64, F64)
    F32DemoteF64 => pop1_push1(stack, F64, F32)
    F64PromoteF32 => pop1_push1(stack, F32, F64)

    // Memory operations - validate memory index, offset, and alignment
    I32Load(m, a, o) => validate_scalar_memop(ctx, stack, 0x28, m, a, o)
    I64Load(m, a, o) => validate_scalar_memop(ctx, stack, 0x29, m, a, o)
    F32Load(m, a, o) => validate_scalar_memop(ctx, stack, 0x2A, m, a, o)
    F64Load(m, a, o) => validate_scalar_memop(ctx, stack, 0x2B, m, a, o)
    I32Load8S(m, a, o) | I32Load8U(m, a, o) =>
      validate_scalar_memop(ctx, stack, 0x2C, m, a, o)
    I32Load16S(m, a, o) | I32Load16U(m, a, o) =>
      validate_scalar_memop(ctx, stack, 0x2E, m, a, o)
    I64Load8S(m, a, o) | I64Load8U(m, a, o) =>
      validate_scalar_memop(ctx, stack, 0x30, m, a, o)
    I64Load16S(m, a, o) | I64Load16U(m, a, o) =>
      validate_scalar_memop(ctx, stack, 0x32, m, a, o)
    I64Load32S(m, a, o) | I64Load32U(m, a, o) =>
      validate_scalar_memop(ctx, stack, 0x34, m, a, o)
    I32Store(m, a, o) => validate_scalar_memop(ctx, stack, 0x36, m, a, o)
    I64Store(m, a, o) => validate_scalar_memop(ctx, stack, 0x37, m, a, o)
    F32Store(m, a, o) => validate_scalar_memop(ctx, stack, 0x38, m, a, o)
    F64Store(m, a, o) => validate_scalar_memop(ctx, stack, 0x39, m, a, o)
    I32Store8(m, a, o) => validate_scalar_memop(ctx, stack, 0x3A, m, a, o)
    I32Store16(m, a, o) => validate_scalar_memop(ctx, stack, 0x3B, m, a, o)
    I64Store8(m, a, o) => validate_scalar_memop(ctx, stack, 0x3C, m, a, o)
    I64Store16(m, a, o) => validate_scalar_memop(ctx, stack, 0x3D, m, a, o)
    I64Store32(m, a, o) => validate_scalar_memop(ctx, stack, 0x3E, m, a, o)
    MemorySize(memidx) =>
      validate_memory_size_or_grow(ctx, stack, memidx, false)
    MemoryGrow(memidx) => validate_memory_size_or_grow(ctx, stack, memidx, true)
    MemoryInit(memidx, data_idx) => {
      if memidx < 0 || memidx >= ctx.mems.length() {
        raise InvalidMemoryIndex(memidx)
      }
      if data_idx < 0 || data_idx >= ctx.data_count {
        raise InvalidDataIndex(data_idx)
      }
      let addr_type = ctx.mems[memidx].addr_type()
      stack.pop(I32) // n (always i32 for data segment offset)
      stack.pop(I32) // s (always i32 for data segment offset)
      stack.pop(addr_type) // d (memory address)
    }
    DataDrop(data_idx) =>
      if data_idx < 0 || data_idx >= ctx.data_count {
        raise InvalidDataIndex(data_idx)
      }
    MemoryCopy(dst, src) => {
      if dst < 0 || dst >= ctx.mems.length() {
        raise InvalidMemoryIndex(dst)
      }
      if src < 0 || src >= ctx.mems.length() {
        raise InvalidMemoryIndex(src)
      }
      let dst_addr_type = ctx.mems[dst].addr_type()
      let src_addr_type = ctx.mems[src].addr_type()
      // The length uses the smaller of the two address types.
      let n_type = if dst_addr_type == I64 && src_addr_type == I64 {
        @types.ValueType::I64
      } else {
        I32
      }
      stack.pop(n_type) // n
      stack.pop(src_addr_type) // s
      stack.pop(dst_addr_type) // d
    }
    MemoryFill(memidx) => {
      if memidx < 0 || memidx >= ctx.mems.length() {
        raise InvalidMemoryIndex(memidx)
      }
      let addr_type = ctx.mems[memidx].addr_type()
      stack.pop(addr_type) // n
      stack.pop(I32) // val (always i32)
      stack.pop(addr_type) // d
    }
    Atomic(subop, memidx, align, offset) =>
      validate_atomic(ctx, stack, subop, memidx, align, offset)

    // Table operations
    TableGet(idx) => {
      if idx < 0 || idx >= ctx.tables.length() {
        raise InvalidTableIndex(idx)
      }
      let table = ctx.tables[idx]
      let idx_type = if table.is_table64 { @types.ValueType::I64 } else { I32 }
      stack.pop(idx_type) // index
      stack.push(table.elem_type)
    }
    TableSet(idx) => {
      if idx < 0 || idx >= ctx.tables.length() {
        raise InvalidTableIndex(idx)
      }
      let table = ctx.tables[idx]
      let idx_type = if table.is_table64 { @types.ValueType::I64 } else { I32 }
      stack.pop(table.elem_type) // value
      stack.pop(idx_type) // index
    }
    TableSize(idx) => {
      if idx < 0 || idx >= ctx.tables.length() {
        raise InvalidTableIndex(idx)
      }
      let table = ctx.tables[idx]
      if table.is_table64 {
        stack.push(I64)
      } else {
        stack.push(I32)
      }
    }
    TableGrow(idx) => {
      if idx < 0 || idx >= ctx.tables.length() {
        raise InvalidTableIndex(idx)
      }
      let table = ctx.tables[idx]
      let idx_type = if table.is_table64 { @types.ValueType::I64 } else { I32 }
      stack.pop(idx_type) // delta
      stack.pop(table.elem_type) // init value
      stack.push(idx_type) // old size or -1
    }
    TableFill(idx) => {
      if idx < 0 || idx >= ctx.tables.length() {
        raise InvalidTableIndex(idx)
      }
      let table = ctx.tables[idx]
      let idx_type = if table.is_table64 { @types.ValueType::I64 } else { I32 }
      stack.pop(idx_type) // n
      stack.pop(table.elem_type) // value
      stack.pop(idx_type) // i
    }
    TableCopy(dst_idx, src_idx) => {
      if dst_idx < 0 || dst_idx >= ctx.tables.length() {
        raise InvalidTableIndex(dst_idx)
      }
      if src_idx < 0 || src_idx >= ctx.tables.length() {
        raise InvalidTableIndex(src_idx)
      }
      // Check that source element type is subtype of destination element type
      let dst_table = ctx.tables[dst_idx]
      let src_table = ctx.tables[src_idx]
      if !is_type_subtype(src_table.elem_type, dst_table.elem_type) {
        raise TypeMismatch(
          "table.copy: source element type \{src_table.elem_type} is not subtype of destination element type \{dst_table.elem_type}",
        )
      }
      // Length uses i64 only if BOTH tables are table64 (minimum of both types)
      let len_type = if dst_table.is_table64 && src_table.is_table64 {
        @types.ValueType::I64
      } else {
        I32
      }
      stack.pop(len_type) // n
      // Source index uses source table's index type
      stack.pop(if src_table.is_table64 { I64 } else { I32 }) // s
      // Dest index uses dest table's index type
      stack.pop(if dst_table.is_table64 { I64 } else { I32 }) // d
    }
    TableInit(table_idx, elem_idx) => {
      // Validate table and elem indices
      if table_idx < 0 || table_idx >= ctx.tables.length() {
        raise InvalidTableIndex(table_idx)
      }
      if elem_idx < 0 || elem_idx >= ctx.elems.length() {
        raise InvalidElemIndex(elem_idx)
      }
      // Check elem segment type matches table element type
      let table = ctx.tables[table_idx]
      let elem_type = ctx.elems[elem_idx]
      if !is_type_subtype(elem_type, table.elem_type) {
        raise TypeMismatch(
          "element segment type \{elem_type} is not subtype of table element type \{table.elem_type}",
        )
      }
      // For table64: d uses table's index type, s and n are always i32
      // (s is offset into elem segment, n is count - both use i32 since elem is i32-indexed)
      let idx_type = if table.is_table64 { @types.ValueType::I64 } else { I32 }
      stack.pop(I32) // n (always i32 - elem segments are i32-indexed)
      stack.pop(I32) // s (always i32 - offset into elem segment)
      stack.pop(idx_type) // d (table's index type)
    }
    ElemDrop(elem_idx) =>
      if elem_idx < 0 || elem_idx >= ctx.elems.length() {
        raise InvalidElemIndex(elem_idx)
      }

    // Reference instructions
    RefNull(ref_type) => {
      validate_value_type(
        ref_type,
        ctx.types,
        stack_switching=ctx.stack_switching,
      )
      stack.push(ref_type)
    }
    RefIsNull => {
      stack.pop_any() |> ignore
      stack.push(I32)
    }
    RefEqInstr => validate_ref_eq_op(stack)
    RefFunc(func_idx) => validate_ref_func_op(ctx, stack, func_idx)
    RefAsNonNull => {
      let nullable_ref = stack.pop_ref_any()
      stack.push(to_non_nullable_ref_type(nullable_ref))
    }
    BrOnNull(label_idx) => validate_br_on_null_op(ctx, stack, label_idx)
    BrOnNonNull(label_idx) => validate_br_on_non_null_op(ctx, stack, label_idx)

    // Control flow
    Nop => ()
    Unreachable => stack.set_polymorphic()
    Drop => stack.pop_any() |> ignore
    Select => validate_untyped_select(stack)
    SelectTyped(types) => {
      // Select must have exactly one result type
      if types.length() != 1 {
        raise TypeMismatch("invalid result arity")
      }
      // Validate type indices
      for ty in types {
        validate_value_type(ty, ctx.types, stack_switching=ctx.stack_switching)
      }
      stack.pop(I32) // condition
      // Pop operands matching result types in reverse
      for i = types.length() - 1; i >= 0; i = i - 1 {
        stack.pop(types[i])
        stack.pop(types[i])
      }
      // Push results
      for ty in types {
        stack.push(ty)
      }
    }

    // Function calls
    Call(func_idx) => validate_call_direct(ctx, stack, func_idx, None)
    CallIndirect(type_idx, table_idx) =>
      validate_call_indirect_op(
        ctx, stack, type_idx, table_idx, "call_indirect", false,
      )
    CallRef(type_idx) => validate_call_ref_op(ctx, stack, type_idx, None)
    ReturnCall(func_idx) =>
      validate_call_direct(ctx, stack, func_idx, Some("return_call"))
    ReturnCallIndirect(type_idx, table_idx) =>
      validate_call_indirect_op(
        ctx, stack, type_idx, table_idx, "return_call_indirect", true,
      )
    ReturnCallRef(type_idx) =>
      validate_call_ref_op(ctx, stack, type_idx, Some("return_call_ref"))
    Block(_, _) | Loop(_, _) | If(_, _, _) | TryTable(_, _, _) =>
      abort("structured control must be validated by the work stack")

    // Branch instructions with proper label validation
    Br(label_idx) => validate_br_op(ctx, stack, label_idx)
    BrIf(label_idx) => validate_br_if_op(ctx, stack, label_idx)
    BrTable(labels, default_label) => {
      stack.pop(I32) // index
      let default_types = ctx.resolve_label_types(default_label)
      let default_len = default_types.length(ctx)
      // Validate all labels have same arity as default
      for label_idx in labels {
        let label_types = ctx.resolve_label_types(label_idx)
        let label_len = label_types.length(ctx)
        if label_len != default_len {
          raise TypeMismatch(
            "br_table labels must have same arity: expected \{default_len}, got \{label_len}",
          )
        }
      }
      default_types.pop_all(ctx, stack)
      stack.set_polymorphic()
    }
    Return => validate_return_op(ctx, stack)

    // Exception handling instructions
    Throw(tag_idx) => {
      // Validate tag index is valid
      if tag_idx < 0 || tag_idx >= ctx.tags.length() {
        raise UnknownTag(tag_idx)
      }
      // Get the tag type and pop its parameters from the stack
      let tag_type = ctx.exception_tag_type(tag_idx)
      for i = tag_type.params.length() - 1; i >= 0; i = i - 1 {
        stack.pop(tag_type.params[i])
      }
      // throw never returns, so set polymorphic
      stack.set_polymorphic()
    }
    ThrowRef => {
      // throw_ref pops an exnref and throws it
      stack.pop(ExnRef)
      stack.set_polymorphic()
    }
    // GC instructions - struct & hot array operations
    StructNew(type_idx) => validate_struct_new_op(ctx, stack, type_idx)
    StructNewDefault(type_idx) =>
      validate_struct_new_default_op(ctx, stack, type_idx)
    StructGet(type_idx, field_idx)
    | StructGetS(type_idx, field_idx)
    | StructGetU(type_idx, field_idx) =>
      validate_struct_get_op(ctx, stack, type_idx, field_idx)
    StructSet(type_idx, field_idx) =>
      validate_struct_set_op(ctx, stack, type_idx, field_idx)
    ArrayNew(type_idx) => validate_array_new_op(ctx, stack, type_idx)
    ArrayNewDefault(type_idx) =>
      validate_array_new_default_op(ctx, stack, type_idx)
    ArrayNewFixed(type_idx, len) =>
      validate_array_new_fixed_op(ctx, stack, type_idx, len)
    ArrayNewData(type_idx, data_idx) => {
      // Pop size (i32), pop offset (i32), push array ref
      let array_type = ctx.get_array_type(type_idx)
      if !is_numeric_or_vector_storage_type(array_type.element.storage_type) {
        raise TypeMismatch("array type is not numeric or vector")
      }
      if data_idx < 0 || data_idx >= ctx.data_count {
        raise TypeMismatch(
          "array.new_data: invalid data segment index \{data_idx}",
        )
      }
      stack.pop(I32)
      stack.pop(I32)
      stack.push(RefArray(type_idx))
    }
    ArrayNewElem(type_idx, elem_idx) => {
      // Pop size (i32), pop offset (i32), push array ref
      let array_type = ctx.get_array_type(type_idx)
      if elem_idx < 0 || elem_idx >= ctx.elems.length() {
        raise InvalidElemIndex(elem_idx)
      }
      let elem_type = ctx.elems[elem_idx]
      let array_elem_type = storage_type_to_value_type(
        array_type.element.storage_type,
      )
      if !is_type_subtype(elem_type, array_elem_type) {
        raise TypeMismatch(
          "array.new_elem: element segment type \{elem_type} incompatible with array element type \{array_elem_type}",
        )
      }
      stack.pop(I32)
      stack.pop(I32)
      stack.push(RefArray(type_idx))
    }
    ArrayGet(type_idx) | ArrayGetS(type_idx) | ArrayGetU(type_idx) =>
      validate_array_get_op(ctx, stack, type_idx)
    ArraySet(type_idx) => validate_array_set_op(ctx, stack, type_idx)
    ArrayLen => {
      // Pop array ref (any array type), push i32
      // RefNullArray(-1) matches any nullable array reference
      stack.pop(RefNullArray(-1))
      stack.push(I32)
    }
    ArrayFill(type_idx) => {
      // Pop n (i32), pop value, pop offset (i32), pop array ref
      let array_type = ctx.get_array_type(type_idx)
      // Check that the array element is mutable
      if !array_type.element.mutable {
        raise TypeMismatch("array.fill on immutable array")
      }
      stack.pop(I32)
      stack.pop(storage_type_to_value_type(array_type.element.storage_type))
      stack.pop(I32)
      stack.pop(RefNullArray(type_idx))
    }
    ArrayCopy(dst_type, src_type) => {
      // Pop n (i32), pop src_offset (i32), pop src, pop dst_offset (i32), pop dst
      let dst_array = ctx.get_array_type(dst_type)
      let src_array = ctx.get_array_type(src_type)
      // Check that the destination array element is mutable
      if !dst_array.element.mutable {
        raise TypeMismatch("array.copy to immutable array")
      }
      // Check that source element type is compatible with destination element type
      let dst_elem = dst_array.element.storage_type
      let src_elem = src_array.element.storage_type
      if dst_elem != src_elem {
        raise TypeMismatch("array.copy: array types do not match")
      }
      stack.pop(I32)
      stack.pop(I32)
      stack.pop(RefNullArray(src_type))
      stack.pop(I32)
      stack.pop(RefNullArray(dst_type))
    }
    ArrayInitData(type_idx, data_idx) => {
      // Pop n (i32), pop src_offset (i32), pop dst_offset (i32), pop array ref
      let array_type = ctx.get_array_type(type_idx)
      // Check that the array element is mutable
      if !array_type.element.mutable {
        raise TypeMismatch("array.init_data on immutable array")
      }
      if !is_numeric_or_vector_storage_type(array_type.element.storage_type) {
        raise TypeMismatch("array type is not numeric or vector")
      }
      // Check data segment exists
      if data_idx < 0 || data_idx >= ctx.data_count {
        raise TypeMismatch(
          "array.init_data: invalid data segment index \{data_idx}",
        )
      }
      stack.pop(I32)
      stack.pop(I32)
      stack.pop(I32)
      stack.pop(RefNullArray(type_idx))
    }
    ArrayInitElem(type_idx, elem_idx) => {
      // Pop n (i32), pop src_offset (i32), pop dst_offset (i32), pop array ref
      let array_type = ctx.get_array_type(type_idx)
      // Check that the array element is mutable
      if !array_type.element.mutable {
        raise TypeMismatch("array.init_elem on immutable array")
      }
      // Check element segment exists and types match
      if elem_idx < 0 || elem_idx >= ctx.elems.length() {
        raise InvalidElemIndex(elem_idx)
      }
      let elem_type = ctx.elems[elem_idx]
      let array_elem_type = storage_type_to_value_type(
        array_type.element.storage_type,
      )
      // Check type compatibility - elem segment type must be subtype of array element type
      if !is_type_subtype(elem_type, array_elem_type) {
        raise TypeMismatch(
          "array.init_elem: element segment type \{elem_type} incompatible with array element type \{array_elem_type}",
        )
      }
      stack.pop(I32)
      stack.pop(I32)
      stack.pop(I32)
      stack.pop(RefNullArray(type_idx))
    }

    // GC instructions - reference casting (simplified validation)
    RefTest(_) | RefTestNull(_) => {
      // Pop ref, push i32
      ignore(stack.pop_any())
      stack.push(I32)
    }
    RefCast(target_type) => {
      // Pop ref, push target type
      ignore(stack.pop_any())
      stack.push(target_type)
    }
    RefCastNull(target_type) => {
      // Pop ref, push nullable target type
      ignore(stack.pop_any())
      stack.push(target_type)
    }
    BrOnCast(label_idx, source_type, target_type) => {
      // br_on_cast: Pop source, branch if cast succeeds (push target to label), push diff on fallthrough
      // Validate: target_type must be a subtype of source_type (can only downcast)
      if !ctx.subtyping_ctx.value_type_subtype(target_type, source_type) {
        raise TypeMismatch(
          "br_on_cast: target type \{target_type} is not a subtype of source type \{source_type}",
        )
      }
      // Check that target_type is compatible with branch label
      let branch_types = ctx.resolve_label_types(label_idx)
      let branch_len = branch_types.length(ctx)
      let diff_type = compute_br_on_cast_fail_diff_type(
        source_type, target_type,
      )
      if branch_len >= 1 {
        let expected = branch_types.at(ctx, branch_len - 1)
        if !ctx.subtyping_ctx.value_type_subtype(target_type, expected) {
          raise TypeMismatch(
            "br_on_cast: branch target type \{target_type} not subtype of label type \{expected}",
          )
        }
      }
      // Pop source and any prefix values passed to the branch label.
      stack.pop(source_type)
      branch_types.pop_prefix(ctx, stack)
      // Fallthrough keeps the same prefix values and refines the cast value to diff.
      branch_types.push_prefix(ctx, stack)
      stack.push(diff_type)
    }
    BrOnCastFail(label_idx, source_type, target_type) => {
      // br_on_cast_fail: Pop source, branch if cast fails (push diff to label), push target on fallthrough
      // Validate: target_type must be a subtype of source_type (can only downcast)
      if !ctx.subtyping_ctx.value_type_subtype(target_type, source_type) {
        raise TypeMismatch(
          "br_on_cast_fail: target type \{target_type} is not a subtype of source type \{source_type}",
        )
      }
      // Check that diff_type is compatible with branch label
      // Diff type: if source is nullable and target is non-nullable, diff is nullable
      // The diff type represents values that fail the cast
      let branch_types = ctx.resolve_label_types(label_idx)
      let branch_len = branch_types.length(ctx)
      let diff_type = compute_br_on_cast_fail_diff_type(
        source_type, target_type,
      )
      if branch_len >= 1 {
        let expected = branch_types.at(ctx, branch_len - 1)
        if !ctx.subtyping_ctx.value_type_subtype(diff_type, expected) {
          raise TypeMismatch(
            "br_on_cast_fail: diff type \{diff_type} not subtype of label type \{expected}",
          )
        }
      }
      // Pop source and branch-prefix values.
      stack.pop(source_type)
      branch_types.pop_prefix(ctx, stack)
      // Fallthrough keeps prefix values and refines to target type.
      branch_types.push_prefix(ctx, stack)
      stack.push(target_type)
    }

    // GC instructions - i31
    RefI31 => {
      // Pop i32, push i31ref
      stack.pop(I32)
      stack.push(RefI31)
    }
    I31GetS | I31GetU => {
      // Pop i31ref, push i32
      stack.pop(RefNullI31)
      stack.push(I32)
    }

    // GC instructions - type conversion
    AnyConvertExtern => {
      // Pop externref, push anyref
      stack.pop(ExternRef)
      stack.push(AnyRef)
    }
    ExternConvertAny => {
      // Pop anyref, push externref
      stack.pop(AnyRef)
      stack.push(ExternRef)
    }

    // SIMD instructions
    _ => validate_instr_simd(ctx, stack, instr)
  }
}

///|
fn is_numeric_or_vector_value_type(ty : @types.ValueType) -> Bool {
  match ty {
    I32 | I64 | F32 | F64 | V128 => true
    _ => false
  }
}

///|
fn is_numeric_or_vector_storage_type(ty : @types.StorageType) -> Bool {
  match ty {
    Packed(_) => true
    Val(v) => is_numeric_or_vector_value_type(v)
  }
}

///|
fn to_non_nullable_ref_type(
  ty : @types.ValueType,
) -> @types.ValueType raise ValidationError {
  match ty {
    // Nullable function/extern refs
    FuncRef => RefFunc
    ExternRef => RefExtern

    // Typed refs
    ContRef => RefCont
    NullContRef => RefNoCont
    RefNullContTyped(idx) => RefContTyped(idx)
    RefNullFuncTyped(idx) => RefFuncTyped(idx)
    RefNullStruct(idx) => RefStruct(idx)
    RefNullArray(idx) => RefArray(idx)

    // Abstract refs
    AnyRef => RefAny
    RefNullEq => RefEq
    RefNullI31 => RefI31
    StructRef => RefStructAbs
    ArrayRef => RefArrayAbs

    // Exn has no dedicated non-null type in current representation.
    ExnRef => ExnRef
    NullRef | NullFuncRef | NullExnRef | NullExternRef => RefNone

    // Already non-null
    RefFunc
    | RefExtern
    | RefFuncTyped(_)
    | RefCont
    | RefNoCont
    | RefContTyped(_)
    | RefStruct(_)
    | RefArray(_)
    | RefAny
    | RefEq
    | RefI31
    | RefStructAbs
    | RefArrayAbs
    | RefNone => ty
    _ => raise TypeMismatch("Expected reference type, got \{ty}")
  }
}

///|
fn to_nullable_ref_type(
  ty : @types.ValueType,
) -> @types.ValueType raise ValidationError {
  match ty {
    // Non-null to nullable
    RefCont => ContRef
    RefNoCont => NullContRef
    RefContTyped(idx) => RefNullContTyped(idx)
    RefFunc => FuncRef
    RefExtern => ExternRef
    RefFuncTyped(idx) => RefNullFuncTyped(idx)
    RefStruct(idx) => RefNullStruct(idx)
    RefArray(idx) => RefNullArray(idx)
    RefAny => AnyRef
    RefEq => RefNullEq
    RefI31 => RefNullI31
    RefStructAbs => StructRef
    RefArrayAbs => ArrayRef
    RefNone => NullRef

    // Already nullable
    FuncRef
    | ExternRef
    | AnyRef
    | ExnRef
    | StructRef
    | ArrayRef
    | RefNullFuncTyped(_)
    | ContRef
    | NullContRef
    | RefNullContTyped(_)
    | RefNullStruct(_)
    | RefNullArray(_)
    | RefNullEq
    | RefNullI31
    | NullRef
    | NullFuncRef
    | NullExnRef
    | NullExternRef => ty
    _ => raise TypeMismatch("Expected reference type, got \{ty}")
  }
}
