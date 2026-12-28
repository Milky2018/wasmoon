///|
/// Single-pass validation and metadata accounting for `#valtype` unboxed
/// streaming leaf instructions (`@parser.ScannedFastLeaf`).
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

  fn mark_mutated_table(t : Int32) -> Unit {
    if t >= 0 && t < mutated_tables.length() {
      mutated_tables[t] = true
    }
  }

  match leaf {
    Const64(op, _) =>
      match op {
        0x42 => stack.push(I64)
        0x43 => stack.push(F32)
        _ => stack.push(F64)
      }
    Simple(op, a, b) =>
      match op {
        // Hot local & constant & arithmetic ops first
        0x20 => {
          if a < 0 || a >= ctx.locals.length() {
            raise InvalidLocalIndex(a)
          }
          if a < ctx.local_init.length() && !ctx.local_init[a] {
            raise UninitializedLocal(a)
          }
          stack.push(ctx.locals[a])
        }
        0x21 => {
          if a < 0 || a >= ctx.locals.length() {
            raise InvalidLocalIndex(a)
          }
          stack.pop(ctx.locals[a])
          if a < ctx.local_init.length() && !ctx.local_init[a] {
            ctx.local_init[a] = true
            ctx.local_init_undo.push(a)
          }
        }
        0x22 => {
          if a < 0 || a >= ctx.locals.length() {
            raise InvalidLocalIndex(a)
          }
          stack.pop(ctx.locals[a])
          stack.push(ctx.locals[a])
          if a < ctx.local_init.length() && !ctx.local_init[a] {
            ctx.local_init[a] = true
            ctx.local_init_undo.push(a)
          }
        }
        0x23 => {
          if a < 0 || a >= ctx.globals.length() {
            raise InvalidGlobalIndex(a)
          }
          stack.push(ctx.globals[a].value_type)
        }
        0x24 => {
          if a < 0 || a >= ctx.globals.length() {
            raise InvalidGlobalIndex(a)
          }
          if !ctx.globals[a].mutable {
            raise TypeMismatch("cannot set immutable global")
          }
          stack.pop(ctx.globals[a].value_type)
        }
        0x41 => stack.push(I32)
        0x42 => stack.push(I64)
        0x43 => stack.push(F32)
        0x44 => stack.push(F64)
        // i32 unary (eqz, clz, ctz, popcnt)
        0x45 | 0x67 | 0x68 | 0x69 => {
          stack.pop(I32)
          stack.push(I32)
        }
        // i32 binary & comparisons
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
        | 0x78 => {
          stack.pop(I32)
          stack.pop(I32)
          stack.push(I32)
        }
        // i64 eqz
        0x50 => {
          stack.pop(I64)
          stack.push(I32)
        }
        // i64 comparisons
        0x51 | 0x52 | 0x53 | 0x54 | 0x55 | 0x56 | 0x57 | 0x58 | 0x59 | 0x5A => {
          stack.pop(I64)
          stack.pop(I64)
          stack.push(I32)
        }
        // i64 unary (clz, ctz, popcnt)
        0x79 | 0x7A | 0x7B => {
          stack.pop(I64)
          stack.push(I64)
        }
        // i64 binary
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
        | 0x8A => {
          stack.pop(I64)
          stack.pop(I64)
          stack.push(I64)
        }
        // f32 comparisons
        0x5B | 0x5C | 0x5D | 0x5E | 0x5F | 0x60 => {
          stack.pop(F32)
          stack.pop(F32)
          stack.push(I32)
        }
        // f32 unary
        0x8B | 0x8C | 0x8D | 0x8E | 0x8F | 0x90 | 0x91 => {
          stack.pop(F32)
          stack.push(F32)
        }
        // f32 binary
        0x92 | 0x93 | 0x94 | 0x95 | 0x96 | 0x97 | 0x98 => {
          stack.pop(F32)
          stack.pop(F32)
          stack.push(F32)
        }
        // f64 comparisons
        0x61 | 0x62 | 0x63 | 0x64 | 0x65 | 0x66 => {
          stack.pop(F64)
          stack.pop(F64)
          stack.push(I32)
        }
        // f64 unary
        0x99 | 0x9A | 0x9B | 0x9C | 0x9D | 0x9E | 0x9F => {
          stack.pop(F64)
          stack.push(F64)
        }
        // f64 binary
        0xA0 | 0xA1 | 0xA2 | 0xA3 | 0xA4 | 0xA5 | 0xA6 => {
          stack.pop(F64)
          stack.pop(F64)
          stack.push(F64)
        }
        // Conversions
        0xA7 => {
          stack.pop(I64)
          stack.push(I32)
        }
        0xA8 | 0xA9 | 0xBC => {
          stack.pop(F32)
          stack.push(I32)
        }
        0xAA | 0xAB => {
          stack.pop(F64)
          stack.push(I32)
        }
        0xAC | 0xAD => {
          stack.pop(I32)
          stack.push(I64)
        }
        0xAE | 0xAF => {
          stack.pop(F32)
          stack.push(I64)
        }
        0xB0 | 0xB1 | 0xBD => {
          stack.pop(F64)
          stack.push(I64)
        }
        0xB2 | 0xB3 | 0xBE => {
          stack.pop(I32)
          stack.push(F32)
        }
        0xB4 | 0xB5 => {
          stack.pop(I64)
          stack.push(F32)
        }
        0xB6 => {
          stack.pop(F64)
          stack.push(F32)
        }
        0xB7 | 0xB8 => {
          stack.pop(I32)
          stack.push(F64)
        }
        0xB9 | 0xBA | 0xBF => {
          stack.pop(I64)
          stack.push(F64)
        }
        0xBB => {
          stack.pop(F32)
          stack.push(F64)
        }
        // Sign-extension
        0xC0 | 0xC1 => {
          require_feature(
            ctx.features.sign_extension,
            "sign-extension",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_SIGN_EXTENSION,
          )
          stack.pop(I32)
          stack.push(I32)
        }
        0xC2 | 0xC3 | 0xC4 => {
          require_feature(
            ctx.features.sign_extension,
            "sign-extension",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_SIGN_EXTENSION,
          )
          stack.pop(I64)
          stack.push(I64)
        }
        // Control & Parametric & Calls
        0x00 => stack.set_polymorphic()
        0x01 => ()
        0x1A => stack.pop_any() |> ignore
        0x1B => {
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
        0x0C => {
          let branch_types = ctx.resolve_label_types(a)
          branch_types.pop_all(ctx, stack)
          stack.set_polymorphic()
        }
        0x0D => {
          stack.pop(I32)
          let branch_types = ctx.resolve_label_types(a)
          branch_types.pop_all(ctx, stack)
          branch_types.push_all(ctx, stack)
        }
        0x0F => {
          for i = ctx.returns.length() - 1; i >= 0; i = i - 1 {
            stack.pop(ctx.returns[i])
          }
          stack.set_polymorphic()
        }
        0x10 => {
          if a < 0 || a >= ctx.funcs.length() {
            raise InvalidFunctionIndex(a)
          }
          let func_type = ctx.get_func_type(ctx.funcs[a])
          let num_params = func_type.params.length()
          for offset in 0..<num_params {
            stack.pop(func_type.params[num_params - 1 - offset])
          }
          for result in func_type.results[:] {
            stack.push(result)
          }
        }
        0x11 => {
          if b < 0 || b >= ctx.tables.length() {
            raise InvalidTableIndex(b)
          }
          let table = ctx.tables[b]
          if !ctx.subtyping_ctx.value_type_subtype(table.elem_type, FuncRef) {
            raise TypeMismatch(
              "call_indirect requires funcref table, got \{table.elem_type}",
            )
          }
          if a < 0 || a >= ctx.types.length() {
            raise InvalidTypeIndex(a)
          }
          let idx_type = if table.is_table64 {
            @types.ValueType::I64
          } else {
            I32
          }
          stack.pop(idx_type)
          let func_type = ctx.get_func_type(a)
          let num_params = func_type.params.length()
          for offset in 0..<num_params {
            stack.pop(func_type.params[num_params - 1 - offset])
          }
          for result in func_type.results[:] {
            stack.push(result)
          }
        }
        0x12 => {
          require_feature(
            ctx.features.tail_call,
            "tail-call",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_TAIL_CALL,
          )
          if a < 0 || a >= ctx.funcs.length() {
            raise InvalidFunctionIndex(a)
          }
          let func_type = ctx.get_func_type(ctx.funcs[a])
          let num_params = func_type.params.length()
          for offset in 0..<num_params {
            stack.pop(func_type.params[num_params - 1 - offset])
          }
          for i = 0; i < func_type.results.length(); i = i + 1 {
            if i >= ctx.returns.length() ||
              !ctx.subtyping_ctx.value_type_subtype(
                func_type.results[i],
                ctx.returns[i],
              ) {
              raise TypeMismatch("return_call result type mismatch")
            }
          }
          if func_type.results.length() != ctx.returns.length() {
            raise TypeMismatch("return_call result count mismatch")
          }
          stack.set_polymorphic()
        }
        0x13 => {
          require_feature(
            ctx.features.tail_call,
            "tail-call",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_TAIL_CALL,
          )
          if b < 0 || b >= ctx.tables.length() {
            raise InvalidTableIndex(b)
          }
          let table = ctx.tables[b]
          if !ctx.subtyping_ctx.value_type_subtype(table.elem_type, FuncRef) {
            raise TypeMismatch(
              "return_call_indirect requires funcref table, got \{table.elem_type}",
            )
          }
          if a < 0 || a >= ctx.types.length() {
            raise InvalidTypeIndex(a)
          }
          let idx_type = if table.is_table64 {
            @types.ValueType::I64
          } else {
            I32
          }
          stack.pop(idx_type)
          let func_type = ctx.get_func_type(a)
          let num_params = func_type.params.length()
          for offset in 0..<num_params {
            stack.pop(func_type.params[num_params - 1 - offset])
          }
          for i = 0; i < func_type.results.length(); i = i + 1 {
            if i >= ctx.returns.length() ||
              !ctx.subtyping_ctx.value_type_subtype(
                func_type.results[i],
                ctx.returns[i],
              ) {
              raise TypeMismatch("return_call_indirect result type mismatch")
            }
          }
          if func_type.results.length() != ctx.returns.length() {
            raise TypeMismatch("return_call_indirect result count mismatch")
          }
          stack.set_polymorphic()
        }
        0x14 => {
          require_feature(
            ctx.features.function_references,
            "function-references",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_FUNCTION_REFERENCES,
          )
          if a < 0 || a >= ctx.types.length() {
            raise InvalidTypeIndex(a)
          }
          let func_type = ctx.get_func_type(a)
          stack.pop(RefNullFuncTyped(a))
          let num_params = func_type.params.length()
          for offset in 0..<num_params {
            stack.pop(func_type.params[num_params - 1 - offset])
          }
          for result in func_type.results[:] {
            stack.push(result)
          }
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
          if a < 0 || a >= ctx.types.length() {
            raise InvalidTypeIndex(a)
          }
          let func_type = ctx.get_func_type(a)
          stack.pop(RefNullFuncTyped(a))
          let num_params = func_type.params.length()
          for offset in 0..<num_params {
            stack.pop(func_type.params[num_params - 1 - offset])
          }
          for i = 0; i < func_type.results.length(); i = i + 1 {
            if i >= ctx.returns.length() ||
              !ctx.subtyping_ctx.value_type_subtype(
                func_type.results[i],
                ctx.returns[i],
              ) {
              raise TypeMismatch("return_call_ref result type mismatch")
            }
          }
          if func_type.results.length() != ctx.returns.length() {
            raise TypeMismatch("return_call_ref result count mismatch")
          }
          stack.set_polymorphic()
        }
        0x08 => {
          require_feature(
            ctx.features.exceptions,
            "exceptions",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_EXCEPTIONS,
          )
          if a < 0 || a >= ctx.tags.length() {
            raise UnknownTag(a)
          }
          let tag_type = ctx.exception_tag_type(a)
          for i = tag_type.params.length() - 1; i >= 0; i = i - 1 {
            stack.pop(tag_type.params[i])
          }
          stack.set_polymorphic()
        }
        0x0A => {
          require_feature(
            ctx.features.exceptions,
            "exceptions",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_EXCEPTIONS,
          )
          stack.pop(ExnRef)
          stack.set_polymorphic()
        }
        // Table & Memory size/grow
        0x25 => {
          require_feature(
            ctx.features.reference_types,
            "reference-types",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_REFERENCE_TYPES,
          )
          if a < 0 || a >= ctx.tables.length() {
            raise InvalidTableIndex(a)
          }
          let table = ctx.tables[a]
          stack.pop(if table.is_table64 { I64 } else { I32 })
          stack.push(table.elem_type)
        }
        0x26 => {
          mark_mutated_table(a)
          require_feature(
            ctx.features.reference_types,
            "reference-types",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_REFERENCE_TYPES,
          )
          if a < 0 || a >= ctx.tables.length() {
            raise InvalidTableIndex(a)
          }
          let table = ctx.tables[a]
          stack.pop(table.elem_type)
          stack.pop(if table.is_table64 { I64 } else { I32 })
        }
        0x3F => {
          if a < 0 || a >= ctx.mems.length() {
            raise InvalidMemoryIndex(a)
          }
          stack.push(ctx.mems[a].addr_type())
        }
        0x40 => {
          if a < 0 || a >= ctx.mems.length() {
            raise InvalidMemoryIndex(a)
          }
          let addr_type = ctx.mems[a].addr_type()
          stack.pop(addr_type)
          stack.push(addr_type)
        }
        // Reference ops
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
          if a < 0 || a >= ctx.funcs.length() {
            raise InvalidFunctionIndex(a)
          }
          if !ctx.declared_funcs.contains(a) {
            raise UndeclaredFunctionReference(a)
          }
          stack.push(RefFuncTyped(ctx.funcs[a]))
        }
        0xD3 => {
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          let val2 = stack.pop_any()
          let val1 = stack.pop_any()
          if !is_subtype_of_eqref(val1) {
            raise TypeMismatch(
              "ref.eq operand must be subtype of eqref, got \{val1}",
            )
          }
          if !is_subtype_of_eqref(val2) {
            raise TypeMismatch(
              "ref.eq operand must be subtype of eqref, got \{val2}",
            )
          }
          stack.push(I32)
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
          let branch_types = ctx.resolve_label_types(a)
          let nullable_ref = stack.pop_ref_any()
          branch_types.pop_all(ctx, stack)
          branch_types.push_all(ctx, stack)
          stack.push(to_non_nullable_ref_type(nullable_ref))
        }
        0xD6 => {
          require_feature(
            ctx.features.function_references,
            "function-references",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_FUNCTION_REFERENCES,
          )
          let branch_types = ctx.resolve_label_types(a)
          let branch_len = branch_types.length(ctx)
          if branch_len == 0 {
            raise TypeMismatch(
              "br_on_non_null target must carry a reference value",
            )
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
        // GC struct & array ops (0xFB00..0xFB1E)
        0xFB00 => {
          check_cont_type(a)
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          let struct_type = ctx.get_struct_type(a)
          for i = struct_type.fields.length() - 1; i >= 0; i = i - 1 {
            stack.pop(
              storage_type_to_value_type(struct_type.fields[i].storage_type),
            )
          }
          stack.push(RefStruct(a))
        }
        0xFB01 => {
          check_cont_type(a)
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          ignore(ctx.get_struct_type(a))
          stack.push(RefStruct(a))
        }
        0xFB02 | 0xFB03 | 0xFB04 => {
          check_cont_type(a)
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          let struct_type = ctx.get_struct_type(a)
          stack.pop(RefNullStruct(a))
          stack.push(
            storage_type_to_value_type(struct_type.fields[b].storage_type),
          )
        }
        0xFB05 => {
          check_cont_type(a)
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          let struct_type = ctx.get_struct_type(a)
          let field = struct_type.fields[b]
          if !field.mutable {
            raise TypeMismatch("struct.set on immutable field")
          }
          stack.pop(storage_type_to_value_type(field.storage_type))
          stack.pop(RefNullStruct(a))
        }
        0xFB06 => {
          check_cont_type(a)
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          let array_type = ctx.get_array_type(a)
          stack.pop(I32)
          stack.pop(storage_type_to_value_type(array_type.element.storage_type))
          stack.push(RefArray(a))
        }
        0xFB07 => {
          check_cont_type(a)
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          ignore(ctx.get_array_type(a))
          stack.pop(I32)
          stack.push(RefArray(a))
        }
        0xFB08 => {
          check_cont_type(a)
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          if b < 0 {
            raise TypeMismatch(
              "array.new_fixed element count exceeds supported stack size",
            )
          }
          let array_type = ctx.get_array_type(a)
          let elem_type = storage_type_to_value_type(
            array_type.element.storage_type,
          )
          for _ in 0..<b {
            stack.pop(elem_type)
          }
          stack.push(RefArray(a))
        }
        0xFB09 => {
          check_cont_type(a)
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          let array_type = ctx.get_array_type(a)
          if !is_numeric_or_vector_storage_type(array_type.element.storage_type) {
            raise TypeMismatch("array type is not numeric or vector")
          }
          if b < 0 || b >= ctx.data_count {
            raise TypeMismatch(
              "array.new_data: invalid data segment index \{b}",
            )
          }
          stack.pop(I32)
          stack.pop(I32)
          stack.push(RefArray(a))
        }
        0xFB0A => {
          check_cont_type(a)
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          let array_type = ctx.get_array_type(a)
          if b < 0 || b >= ctx.elems.length() {
            raise InvalidElemIndex(b)
          }
          let elem_type = ctx.elems[b]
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
          stack.push(RefArray(a))
        }
        0xFB0B | 0xFB0C | 0xFB0D => {
          check_cont_type(a)
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          let array_type = ctx.get_array_type(a)
          stack.pop(I32)
          stack.pop(RefNullArray(a))
          stack.push(
            storage_type_to_value_type(array_type.element.storage_type),
          )
        }
        0xFB0E => {
          check_cont_type(a)
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          let array_type = ctx.get_array_type(a)
          if !array_type.element.mutable {
            raise TypeMismatch("array.set on immutable array")
          }
          stack.pop(storage_type_to_value_type(array_type.element.storage_type))
          stack.pop(I32)
          stack.pop(RefNullArray(a))
        }
        0xFB0F => {
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          stack.pop(RefNullArray(-1))
          stack.push(I32)
        }
        0xFB10 => {
          check_cont_type(a)
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          let array_type = ctx.get_array_type(a)
          if !array_type.element.mutable {
            raise TypeMismatch("array.fill on immutable array")
          }
          stack.pop(I32)
          stack.pop(storage_type_to_value_type(array_type.element.storage_type))
          stack.pop(I32)
          stack.pop(RefNullArray(a))
        }
        0xFB11 => {
          check_cont_type(a)
          check_cont_type(b)
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          let dst_array = ctx.get_array_type(a)
          let src_array = ctx.get_array_type(b)
          if !dst_array.element.mutable {
            raise TypeMismatch("array.copy to immutable array")
          }
          if dst_array.element.storage_type != src_array.element.storage_type {
            raise TypeMismatch("array.copy: array types do not match")
          }
          stack.pop(I32)
          stack.pop(I32)
          stack.pop(RefNullArray(b))
          stack.pop(I32)
          stack.pop(RefNullArray(a))
        }
        0xFB12 => {
          check_cont_type(a)
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          let array_type = ctx.get_array_type(a)
          if !array_type.element.mutable {
            raise TypeMismatch("array.init_data on immutable array")
          }
          if !is_numeric_or_vector_storage_type(array_type.element.storage_type) {
            raise TypeMismatch("array type is not numeric or vector")
          }
          if b < 0 || b >= ctx.data_count {
            raise TypeMismatch(
              "array.init_data: invalid data segment index \{b}",
            )
          }
          stack.pop(I32)
          stack.pop(I32)
          stack.pop(I32)
          stack.pop(RefNullArray(a))
        }
        0xFB13 => {
          check_cont_type(a)
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          let array_type = ctx.get_array_type(a)
          if !array_type.element.mutable {
            raise TypeMismatch("array.init_elem on immutable array")
          }
          if b < 0 || b >= ctx.elems.length() {
            raise InvalidElemIndex(b)
          }
          let elem_type = ctx.elems[b]
          let array_elem_type = storage_type_to_value_type(
            array_type.element.storage_type,
          )
          if !is_type_subtype(elem_type, array_elem_type) {
            raise TypeMismatch(
              "array.init_elem: element segment type \{elem_type} incompatible with array element type \{array_elem_type}",
            )
          }
          stack.pop(I32)
          stack.pop(I32)
          stack.pop(I32)
          stack.pop(RefNullArray(a))
        }
        0xFB1A => {
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          stack.pop(ExternRef)
          stack.push(AnyRef)
        }
        0xFB1B => {
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          stack.pop(AnyRef)
          stack.push(ExternRef)
        }
        0xFB1C => {
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          stack.pop(I32)
          stack.push(RefI31)
        }
        0xFB1D | 0xFB1E => {
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          stack.pop(RefNullI31)
          stack.push(I32)
        }
        // 0xFC ops
        0xFC00 | 0xFC01 => {
          require_feature(
            ctx.features.saturating_float_to_int,
            "saturating-float-to-int",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_SATURATING_FLOAT_TO_INT,
          )
          stack.pop(F32)
          stack.push(I32)
        }
        0xFC02 | 0xFC03 => {
          require_feature(
            ctx.features.saturating_float_to_int,
            "saturating-float-to-int",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_SATURATING_FLOAT_TO_INT,
          )
          stack.pop(F64)
          stack.push(I32)
        }
        0xFC04 | 0xFC05 => {
          require_feature(
            ctx.features.saturating_float_to_int,
            "saturating-float-to-int",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_SATURATING_FLOAT_TO_INT,
          )
          stack.pop(F32)
          stack.push(I64)
        }
        0xFC06 | 0xFC07 => {
          require_feature(
            ctx.features.saturating_float_to_int,
            "saturating-float-to-int",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_SATURATING_FLOAT_TO_INT,
          )
          stack.pop(F64)
          stack.push(I64)
        }
        0xFC08 => {
          require_feature(
            ctx.bulk_memory,
            "bulk-memory",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_BULK_MEMORY,
          )
          if a < 0 || a >= ctx.mems.length() {
            raise InvalidMemoryIndex(a)
          }
          if b < 0 || b >= ctx.data_count {
            raise InvalidDataIndex(b)
          }
          let addr_type = ctx.mems[a].addr_type()
          stack.pop(I32)
          stack.pop(I32)
          stack.pop(addr_type)
        }
        0xFC09 => {
          require_feature(
            ctx.bulk_memory,
            "bulk-memory",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_BULK_MEMORY,
          )
          if a < 0 || a >= ctx.data_count {
            raise InvalidDataIndex(a)
          }
        }
        0xFC0A => {
          require_feature(
            ctx.bulk_memory,
            "bulk-memory",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_BULK_MEMORY,
          )
          if a < 0 || a >= ctx.mems.length() {
            raise InvalidMemoryIndex(a)
          }
          if b < 0 || b >= ctx.mems.length() {
            raise InvalidMemoryIndex(b)
          }
          let dst_addr_type = ctx.mems[a].addr_type()
          let src_addr_type = ctx.mems[b].addr_type()
          let n_type = if dst_addr_type == I64 && src_addr_type == I64 {
            @types.ValueType::I64
          } else {
            I32
          }
          stack.pop(n_type)
          stack.pop(src_addr_type)
          stack.pop(dst_addr_type)
        }
        0xFC0B => {
          require_feature(
            ctx.bulk_memory,
            "bulk-memory",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_BULK_MEMORY,
          )
          if a < 0 || a >= ctx.mems.length() {
            raise InvalidMemoryIndex(a)
          }
          let addr_type = ctx.mems[a].addr_type()
          stack.pop(addr_type)
          stack.pop(I32)
          stack.pop(addr_type)
        }
        0xFC0C => {
          mark_mutated_table(a)
          require_feature(
            ctx.bulk_memory,
            "bulk-memory",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_BULK_MEMORY,
          )
          if a < 0 || a >= ctx.tables.length() {
            raise InvalidTableIndex(a)
          }
          if b < 0 || b >= ctx.elems.length() {
            raise InvalidElemIndex(b)
          }
          let table = ctx.tables[a]
          let elem_type = ctx.elems[b]
          if !is_type_subtype(elem_type, table.elem_type) {
            raise TypeMismatch(
              "element segment type \{elem_type} is not subtype of table element type \{table.elem_type}",
            )
          }
          let idx_type = if table.is_table64 {
            @types.ValueType::I64
          } else {
            I32
          }
          stack.pop(I32)
          stack.pop(I32)
          stack.pop(idx_type)
        }
        0xFC0D => {
          require_feature(
            ctx.bulk_memory,
            "bulk-memory",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_BULK_MEMORY,
          )
          if a < 0 || a >= ctx.elems.length() {
            raise InvalidElemIndex(a)
          }
        }
        0xFC0E => {
          mark_mutated_table(a)
          require_feature(
            ctx.bulk_memory,
            "bulk-memory",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_BULK_MEMORY,
          )
          if a < 0 || a >= ctx.tables.length() {
            raise InvalidTableIndex(a)
          }
          if b < 0 || b >= ctx.tables.length() {
            raise InvalidTableIndex(b)
          }
          let dst_table = ctx.tables[a]
          let src_table = ctx.tables[b]
          if !is_type_subtype(src_table.elem_type, dst_table.elem_type) {
            raise TypeMismatch(
              "table.copy: source element type \{src_table.elem_type} is not subtype of destination element type \{dst_table.elem_type}",
            )
          }
          let len_type = if dst_table.is_table64 && src_table.is_table64 {
            @types.ValueType::I64
          } else {
            I32
          }
          stack.pop(len_type)
          stack.pop(if src_table.is_table64 { I64 } else { I32 })
          stack.pop(if dst_table.is_table64 { I64 } else { I32 })
        }
        0xFC0F => {
          mark_mutated_table(a)
          require_feature(
            ctx.features.reference_types,
            "reference-types",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_REFERENCE_TYPES,
          )
          if a < 0 || a >= ctx.tables.length() {
            raise InvalidTableIndex(a)
          }
          let table = ctx.tables[a]
          let idx_type = if table.is_table64 {
            @types.ValueType::I64
          } else {
            I32
          }
          stack.pop(idx_type)
          stack.pop(table.elem_type)
          stack.push(idx_type)
        }
        0xFC10 => {
          require_feature(
            ctx.features.reference_types,
            "reference-types",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_REFERENCE_TYPES,
          )
          if a < 0 || a >= ctx.tables.length() {
            raise InvalidTableIndex(a)
          }
          stack.push(if ctx.tables[a].is_table64 { I64 } else { I32 })
        }
        0xFC11 => {
          mark_mutated_table(a)
          require_feature(
            ctx.features.reference_types,
            "reference-types",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_REFERENCE_TYPES,
          )
          if a < 0 || a >= ctx.tables.length() {
            raise InvalidTableIndex(a)
          }
          let table = ctx.tables[a]
          let idx_type = if table.is_table64 {
            @types.ValueType::I64
          } else {
            I32
          }
          stack.pop(idx_type)
          stack.pop(table.elem_type)
          stack.pop(idx_type)
        }
        0xFC13 | 0xFC14 => {
          stack.pop(I64)
          stack.pop(I64)
          stack.pop(I64)
          stack.pop(I64)
          stack.push(I64)
          stack.push(I64)
        }
        0xFC15 | 0xFC16 => {
          stack.pop(I64)
          stack.pop(I64)
          stack.push(I64)
          stack.push(I64)
        }
        _ => abort("unhandled ScannedFastLeaf::Simple opcode")
      }
    Mem(op, memidx, align, offset) => {
      let mem = ctx.memory_type(memidx)
      validate_mem_offset(mem, offset)
      let addr_ty = mem.addr_type()
      match op {
        0x28 => {
          validate_memory_alignment(align, 2, "i32.load")
          stack.pop(addr_ty)
          stack.push(I32)
        }
        0x29 => {
          validate_memory_alignment(align, 3, "i64.load")
          stack.pop(addr_ty)
          stack.push(I64)
        }
        0x2A => {
          validate_memory_alignment(align, 2, "f32.load")
          stack.pop(addr_ty)
          stack.push(F32)
        }
        0x2B => {
          validate_memory_alignment(align, 3, "f64.load")
          stack.pop(addr_ty)
          stack.push(F64)
        }
        0x2C | 0x2D => {
          validate_memory_alignment(align, 0, "i32.load8")
          stack.pop(addr_ty)
          stack.push(I32)
        }
        0x2E | 0x2F => {
          validate_memory_alignment(align, 1, "i32.load16")
          stack.pop(addr_ty)
          stack.push(I32)
        }
        0x30 | 0x31 => {
          validate_memory_alignment(align, 0, "i64.load8")
          stack.pop(addr_ty)
          stack.push(I64)
        }
        0x32 | 0x33 => {
          validate_memory_alignment(align, 1, "i64.load16")
          stack.pop(addr_ty)
          stack.push(I64)
        }
        0x34 | 0x35 => {
          validate_memory_alignment(align, 2, "i64.load32")
          stack.pop(addr_ty)
          stack.push(I64)
        }
        0x36 => {
          validate_memory_alignment(align, 2, "i32.store")
          stack.pop(I32)
          stack.pop(addr_ty)
        }
        0x37 => {
          validate_memory_alignment(align, 3, "i64.store")
          stack.pop(I64)
          stack.pop(addr_ty)
        }
        0x38 => {
          validate_memory_alignment(align, 2, "f32.store")
          stack.pop(F32)
          stack.pop(addr_ty)
        }
        0x39 => {
          validate_memory_alignment(align, 3, "f64.store")
          stack.pop(F64)
          stack.pop(addr_ty)
        }
        0x3A => {
          validate_memory_alignment(align, 0, "i32.store8")
          stack.pop(I32)
          stack.pop(addr_ty)
        }
        0x3B => {
          validate_memory_alignment(align, 1, "i32.store16")
          stack.pop(I32)
          stack.pop(addr_ty)
        }
        0x3C => {
          validate_memory_alignment(align, 0, "i64.store8")
          stack.pop(I64)
          stack.pop(addr_ty)
        }
        0x3D => {
          validate_memory_alignment(align, 1, "i64.store16")
          stack.pop(I64)
          stack.pop(addr_ty)
        }
        _ => {
          validate_memory_alignment(align, 2, "i64.store32")
          stack.pop(I64)
          stack.pop(addr_ty)
        }
      }
    }
    RefOp(op, vt) =>
      match op {
        0xD0 => {
          require_feature(
            ctx.features.reference_types,
            "reference-types",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_REFERENCE_TYPES,
          )
          ctx.features.check_type(vt, used=Some(ctx.used_features))
          validate_value_type(
            vt,
            ctx.types,
            stack_switching=ctx.stack_switching,
          )
          stack.push(vt)
        }
        0xFB14 | 0xFB15 => {
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          ctx.features.check_type(vt, used=Some(ctx.used_features))
          ignore(stack.pop_any())
          stack.push(I32)
        }
        _ => {
          require_feature(
            ctx.features.gc,
            "gc",
            used=Some(ctx.used_features),
            bit=FEATURE_BIT_GC,
          )
          ctx.features.check_type(vt, used=Some(ctx.used_features))
          ignore(stack.pop_any())
          stack.push(vt)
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
        _ => ()
      }
      ctx.features.check_instruction(instr, used=Some(ctx.used_features))
      validate_leaf_instr(ctx, stack, instr)
    }
  }
}
