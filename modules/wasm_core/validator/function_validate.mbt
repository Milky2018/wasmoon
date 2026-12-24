///|
fn init_function_validation_context(
  ctx : ValidationContext,
  func_type : @types.FuncType,
  declared_locals : ArrayView[@types.ValueType],
  func_idx : Int32?,
) -> ValidationContext raise ValidationError {
  for i, local_type in declared_locals {
    ctx.features.check_type(local_type, used=Some(ctx.used_features)) catch {
      DisabledFeature(name, _) if func_idx is Some(index) =>
        raise DisabledFeature(
          name,
          Some(
            "func[\{index}] local[\{func_type.params.length() + i}]: \{local_type}",
          ),
        )
      error => raise error
    }
    validate_value_type(
      local_type,
      ctx.types,
      stack_switching=ctx.stack_switching,
    )
  }
  let local_count = func_type.params.length() + declared_locals.length()
  let locals : Array[@types.ValueType] = Array(capacity=local_count)
  let local_init : Array[Bool] = Array(capacity=local_count)
  for param in func_type.params[:] {
    locals.push(param)
    local_init.push(true)
  }
  for local_type in declared_locals {
    locals.push(local_type)
    local_init.push(!is_non_nullable_ref(local_type))
  }
  { ..ctx, locals, labels: [], returns: func_type.results, local_init, }
}

///|
fn validate_block_signature(
  ctx : ValidationContext,
  current : OperandStack,
  bt : @types.BlockType,
) -> (ReadOnlyArray[@types.ValueType], ReadOnlyArray[@types.ValueType]) raise ValidationError {
  let results = ReadOnlyArray::from_array(get_block_results(ctx, bt))
  let params = ReadOnlyArray::from_array(get_block_params(ctx, bt))
  if results.length() > 1 || !params.is_empty() {
    require_feature(
      ctx.features.multi_value,
      "multi-value",
      used=Some(ctx.used_features),
      bit=FEATURE_BIT_MULTI_VALUE,
    )
  }
  for t in results[:] {
    ctx.features.check_type(t, used=Some(ctx.used_features))
  }
  for t in params[:] {
    ctx.features.check_type(t, used=Some(ctx.used_features))
  }
  for i = params.length() - 1; i >= 0; i = i - 1 {
    current.pop(params[i])
  }
  (params, results)
}

///|
fn verify_function_return_stack(
  stack : OperandStack,
  func_type : @types.FuncType,
  func_idx : Int32?,
) -> Unit raise ValidationError {
  try {
    let expected_height = func_type.results.length()
    stack.check_height(expected_height, "function return")
    let results_count = func_type.results.length()
    for offset in 0..<results_count {
      let i = results_count - 1 - offset
      stack.pop(func_type.results[i])
    }
  } catch {
    error =>
      match func_idx {
        Some(index) =>
          raise WithContext(
            ValidationErrorContext::from_error(error).with_func_idx(index),
          )
        None => raise error
      }
  }
}

///|
/// Validate a function body
fn validate_function(
  ctx : ValidationContext,
  func_type : @types.FuncType,
  code : @types.FunctionCode,
  func_idx? : Int32,
) -> Unit raise ValidationError {
  let func_ctx = init_function_validation_context(
    ctx,
    func_type,
    code.locals[:],
    func_idx,
  )
  let stack = OperandStack(func_ctx.subtyping_ctx)
  validate_expr(func_ctx, stack, code.body, func_idx?)
  verify_function_return_stack(stack, func_type, func_idx)
}

///|
/// Use the same worklist for raw and contextual validation. A contextual
/// error identifies the enclosing top-level instruction.
fn validate_expr(
  ctx : ValidationContext,
  stack : OperandStack,
  instrs : ArrayView[@types.Instruction],
  func_idx? : Int32,
) -> Unit raise ValidationError {
  let tasks : Array[ValidationTask] = [Sequence(instrs, stack)]
  let mut instr_offset = 0
  try {
    while tasks.pop() is Some(task) {
      match task {
        Sequence(sequence, current) => {
          let record_offset = func_idx is Some(_) &&
            physical_equal(current, stack)
          let sequence_offset = instrs.length() - sequence.length()
          for index, instr in sequence {
            if record_offset {
              instr_offset = sequence_offset + index
            }
            ctx.features.check_instruction(instr, used=Some(ctx.used_features))
            let (bt, body, alternative, kind, exit_name) = match instr {
              Block(bt, body) => (bt, body, None, BlockLabel, "block exit")
              Loop(bt, body) => (bt, body, None, LoopLabel, "loop exit")
              If(bt, body, other) => {
                current.pop(I32)
                (bt, body, Some(other), BlockLabel, "if-then exit")
              }
              TryTable(bt, _, body) =>
                (bt, body, None, BlockLabel, "try_table exit")
              _ => {
                validate_leaf_instr(ctx, current, instr)
                continue
              }
            }
            let (params, results) = validate_block_signature(ctx, current, bt)
            // Catch targets refer to the enclosing labels, before entering the try.
            if instr is TryTable(_, handlers, _) {
              validate_catch_handlers(ctx, handlers)
            }
            let saved_init = ctx.local_init.copy()
            ctx.labels.push({ kind, block_type: bt, })
            if index + 1 < sequence.length() {
              tasks.push(Sequence(sequence[index + 1:], current))
            }
            tasks.push(ExitControl(current, results[:]))
            if alternative is Some(other) {
              let other_stack = OperandStack(ctx.subtyping_ctx)
              for param in params[:] {
                other_stack.push(param)
              }
              tasks.push(
                FinishBranch(
                  other_stack,
                  results[:],
                  saved_init,
                  "if-else exit",
                ),
              )
              tasks.push(Sequence(other[:], other_stack))
            }
            let inner = OperandStack(ctx.subtyping_ctx)
            for param in params[:] {
              inner.push(param)
            }
            tasks.push(FinishBranch(inner, results[:], saved_init, exit_name))
            tasks.push(Sequence(body[:], inner))
            break
          }
        }
        FinishBranch(inner, results, saved_init, exit_name) => {
          inner.check_height(results.length(), exit_name)
          for i = results.length() - 1; i >= 0; i = i - 1 {
            inner.pop(results[i])
          }
          // Each branch starts with the enclosing definite-initialization state.
          ctx.local_init.mut_view().blit_from_array(saved_init[:])
        }
        ExitControl(outer, results) => {
          ctx.labels.pop() |> ignore
          for result in results {
            outer.push(result)
          }
        }
      }
    }
  } catch {
    DisabledFeature(name, _) if func_idx is Some(index) =>
      raise DisabledFeature(
        name,
        Some(
          "func[\{index}] instruction[\{instr_offset}]: \{instrs[instr_offset]}",
        ),
      )
    error =>
      if func_idx is Some(index) {
        raise WithContext(
          ValidationErrorContext::from_error(error)
          .with_func_idx(index)
          .with_instr_offset(instr_offset)
          .with_instruction(instrs[instr_offset].to_string()),
        )
      } else {
        raise error
      }
  }
}

///|
priv enum ValidationTask {
  Sequence(ArrayView[@types.Instruction], OperandStack)
  FinishBranch(OperandStack, ArrayView[@types.ValueType], Array[Bool], String)
  ExitControl(OperandStack, ArrayView[@types.ValueType])
}

///|
fn validate_catch_handlers(
  ctx : ValidationContext,
  handlers : ArrayView[@types.CatchHandler],
) -> Unit raise ValidationError {
  for handler in handlers {
    let (tag, label, carries_ref, name) = match handler {
      Catch(tag, label) => (Some(tag), label, false, "catch")
      CatchRef(tag, label) => (Some(tag), label, true, "catch_ref")
      CatchAll(label) => (None, label, false, "catch_all")
      CatchAllRef(label) => (None, label, true, "catch_all_ref")
    }
    if tag is Some(index) && (index < 0 || index >= ctx.tags.length()) {
      raise UnknownTag(index)
    }
    if label < 0 || label > ctx.labels.length() {
      raise InvalidLabelIndex(label)
    }
    let expected = if label == ctx.labels.length() {
      ctx.returns
    } else {
      ReadOnlyArray::from_array(
        get_label_types(ctx, ctx.labels[ctx.labels.length() - 1 - label]),
      )
    }
    let params = match tag {
      Some(index) => ctx.exception_tag_type(index).params
      None => []
    }
    let arity = params.length() + (if carries_ref { 1 } else { 0 })
    if arity != expected.length() {
      let supplied = match handler {
        Catch(_, _) => "tag has \{params.length()} params"
        CatchRef(_, _) => "tag has \{params.length()} params + exnref"
        CatchAll(_) => "provides 0 values"
        CatchAllRef(_) => "provides 1 value (exnref)"
      }
      raise TypeMismatch(
        "\{name} handler arity mismatch: \{supplied}, label expects \{expected.length()}",
      )
    }
    for i, param in params[:] {
      if !ctx.subtyping_ctx.value_type_subtype(param, expected[i]) {
        raise TypeMismatch(
          "\{name} handler type mismatch: tag param \{i} has type \{param}, label expects \{expected[i]}",
        )
      }
    }
    if carries_ref &&
      !ctx.subtyping_ctx.value_type_subtype(ExnRef, expected[params.length()]) {
      raise TypeMismatch(
        "\{name} handler type mismatch: exception reference cannot enter label type \{expected[params.length()]}",
      )
    }
  }
}

///|
priv struct StreamControlFrame {
  outer_stack : OperandStack
  params : ReadOnlyArray[@types.ValueType]
  results : ReadOnlyArray[@types.ValueType]
  saved_init : Array[Bool]
  is_if : Bool
  mut seen_else : Bool
  mut exit_name : String
}

///|
/// Validate a single function body directly from a `@parser` instruction stream
/// without allocating `@types.Instruction` AST slices.
fn validate_streamed_function(
  ctx : ValidationContext,
  func_type : @types.FuncType,
  declared_locals : ArrayView[@types.ValueType],
  stream : (
    (@parser.ScannedControlOp) -> Unit raise Error,
    (@types.Instruction) -> Unit raise Error,
  ) -> Unit raise Error,
  func_idx~ : Int32? = None,
  mutated_tables : FixedArray[Bool],
  cont_gc_type_mask : FixedArray[Bool],
  uses_cont_gc : Ref[Bool],
  units : Ref[Int64],
  max_depth : Ref[Int32],
) -> Unit raise Error {
  units.val += declared_locals.length().to_int64()
  let func_ctx = init_function_validation_context(
    ctx, func_type, declared_locals, func_idx,
  )
  let mut current = OperandStack(func_ctx.subtyping_ctx)
  let frames : Array[StreamControlFrame] = []
  let mut top_instr_offset = -1
  let mut current_instr_text : String? = None

  fn wrap_validation_error(err : ValidationError) -> ValidationError {
    match err {
      DisabledFeature(name, None) if func_idx is Some(index) => {
        let off = if top_instr_offset >= 0 { top_instr_offset } else { 0 }
        let text = current_instr_text.unwrap_or("control")
        DisabledFeature(
          name,
          Some("func[\{index}] instruction[\{off}]: \{text}"),
        )
      }
      DisabledFeature(_, _) => err
      other =>
        match func_idx {
          Some(index) => {
            let mut details = ValidationErrorContext::from_error(other).with_func_idx(
              index,
            )
            if top_instr_offset >= 0 {
              details = details.with_instr_offset(top_instr_offset)
            }
            if current_instr_text is Some(text) {
              details = details.with_instruction(text)
            }
            WithContext(details)
          }
          None => other
        }
    }
  }

  fn check_cont_type(index : Int32) -> Unit {
    if !uses_cont_gc.val &&
      index >= 0 &&
      index < cont_gc_type_mask.length() &&
      cont_gc_type_mask[index] {
      uses_cont_gc.val = true
    }
  }

  stream(
    fn(control_op) raise Error {
      try {
        match control_op {
          Block(bt) | Loop(bt) | If(bt) | TryTable(bt, _) => {
            let op_name = match control_op {
              Block(_) => "block"
              Loop(_) => "loop"
              If(_) => "if"
              TryTable(_, _) => "try_table"
              _ => "block"
            }
            current_instr_text = Some(op_name)
            if frames.is_empty() {
              top_instr_offset += 1
            }
            units.val += 1L
            let next_depth = frames.length() + 1
            if next_depth > max_depth.val {
              max_depth.val = next_depth
            }
            let (kind, exit_name, is_if) = match control_op {
              Block(_) => (BlockLabel, "block exit", false)
              Loop(_) => (LoopLabel, "loop exit", false)
              If(_) => {
                current.pop(I32)
                (BlockLabel, "if-then exit", true)
              }
              TryTable(_, handlers) => {
                units.val += handlers.length().to_int64()
                require_feature(
                  func_ctx.features.exceptions,
                  "exceptions",
                  used=Some(func_ctx.used_features),
                  bit=FEATURE_BIT_EXCEPTIONS,
                )
                (BlockLabel, "try_table exit", false)
              }
              _ => (BlockLabel, "block exit", false)
            }
            let (params, results) = validate_block_signature(
              func_ctx, current, bt,
            )
            if control_op is TryTable(_, handlers) {
              validate_catch_handlers(func_ctx, handlers[:])
            }
            let saved_init = func_ctx.local_init.copy()
            func_ctx.labels.push({ kind, block_type: bt, })
            frames.push({
              outer_stack: current,
              params,
              results,
              saved_init,
              is_if,
              seen_else: false,
              exit_name,
            })
            let inner = OperandStack(func_ctx.subtyping_ctx)
            for p in params[:] {
              inner.push(p)
            }
            current = inner
          }
          Else => {
            current_instr_text = Some("else")
            let frame = frames[frames.length() - 1]
            current.check_height(frame.results.length(), "if-then exit")
            for i = frame.results.length() - 1; i >= 0; i = i - 1 {
              current.pop(frame.results[i])
            }
            func_ctx.local_init.mut_view().blit_from_array(frame.saved_init[:])
            frame.seen_else = true
            frame.exit_name = "if-else exit"
            let else_stack = OperandStack(func_ctx.subtyping_ctx)
            for p in frame.params[:] {
              else_stack.push(p)
            }
            current = else_stack
          }
          End => {
            current_instr_text = Some("end")
            let frame = frames.pop().unwrap()
            current.check_height(frame.results.length(), frame.exit_name)
            for i = frame.results.length() - 1; i >= 0; i = i - 1 {
              current.pop(frame.results[i])
            }
            if frame.is_if && !frame.seen_else {
              let empty_else = OperandStack(func_ctx.subtyping_ctx)
              for p in frame.params[:] {
                empty_else.push(p)
              }
              empty_else.check_height(frame.results.length(), "if-else exit")
              for i = frame.results.length() - 1; i >= 0; i = i - 1 {
                empty_else.pop(frame.results[i])
              }
            }
            func_ctx.local_init.mut_view().blit_from_array(frame.saved_init[:])
            func_ctx.labels.pop() |> ignore
            current = frame.outer_stack
            for r in frame.results[:] {
              current.push(r)
            }
          }
        }
      } catch {
        err => raise wrap_validation_error(err)
      }
    },
    fn(instr) raise Error {
      if frames.is_empty() {
        top_instr_offset += 1
      }
      units.val += 1L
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
        StructNew(idx)
        | StructNewDefault(idx)
        | StructGet(idx, _)
        | StructGetS(idx, _)
        | StructGetU(idx, _)
        | StructSet(idx, _)
        | ArrayNew(idx)
        | ArrayNewDefault(idx)
        | ArrayNewFixed(idx, _)
        | ArrayNewData(idx, _)
        | ArrayNewElem(idx, _)
        | ArrayGet(idx)
        | ArrayGetS(idx)
        | ArrayGetU(idx)
        | ArraySet(idx)
        | ArrayFill(idx)
        | ArrayInitData(idx, _)
        | ArrayInitElem(idx, _) => check_cont_type(idx)
        ArrayCopy(dst, src) => {
          check_cont_type(dst)
          check_cont_type(src)
        }
        _ => ()
      }
      try {
        func_ctx.features.check_instruction(
          instr,
          used=Some(func_ctx.used_features),
        )
        validate_leaf_instr(func_ctx, current, instr)
      } catch {
        err => {
          if func_idx is Some(_) {
            current_instr_text = Some(instr.to_string())
          }
          raise wrap_validation_error(err)
        }
      }
    },
  )

  verify_function_return_stack(current, func_type, func_idx)
}
