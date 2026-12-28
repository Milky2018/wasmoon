///|
fn reset_function_validation_context(
  ctx : ValidationContext,
  func_type : @types.FuncType,
  declared_locals : ArrayView[@types.ValueType],
  func_idx : Int32?,
) -> Unit raise ValidationError {
  let mut has_uninit_local = false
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
    if is_non_nullable_ref(local_type) {
      has_uninit_local = true
    }
  }
  ctx.locals.clear()
  for param in func_type.params[:] {
    ctx.locals.push(param)
  }
  for local_type in declared_locals {
    ctx.locals.push(local_type)
  }
  ctx.local_init.clear()
  ctx.local_init_undo.clear()
  if has_uninit_local {
    for _ in func_type.params[:] {
      ctx.local_init.push(true)
    }
    for local_type in declared_locals {
      ctx.local_init.push(!is_non_nullable_ref(local_type))
    }
  }
  ctx.labels.clear()
  ctx.returns = func_type.results
}

///|
fn init_function_validation_context(
  ctx : ValidationContext,
  func_type : @types.FuncType,
  declared_locals : ArrayView[@types.ValueType],
  func_idx : Int32?,
) -> ValidationContext raise ValidationError {
  let local_count = func_type.params.length() + declared_locals.length()
  let child : ValidationContext = {
    ..ctx,
    locals: Array(capacity=local_count),
    labels: [],
    returns: func_type.results,
    local_init: [],
    local_init_undo: [],
  }
  reset_function_validation_context(child, func_type, declared_locals, func_idx)
  child
}

///|
#valtype
priv struct BlockSignature {
  params : LabelTypes
  results : LabelTypes
}

///|
#inline
fn validate_value_block_signature(
  ctx : ValidationContext,
  t : @types.ValueType,
) -> BlockSignature raise ValidationError {
  validate_value_type(t, ctx.types, stack_switching=ctx.stack_switching)
  ctx.features.check_type(t, used=Some(ctx.used_features))
  { params: Zero, results: One(t), }
}

///|
#inline
fn validate_type_index_block_signature(
  ctx : ValidationContext,
  current : OperandStack,
  idx : Int32,
) -> BlockSignature raise ValidationError {
  let ft = ctx.get_func_type(idx)
  if ft.results.length() > 1 || !ft.params.is_empty() {
    require_feature(
      ctx.features.multi_value,
      "multi-value",
      used=Some(ctx.used_features),
      bit=FEATURE_BIT_MULTI_VALUE,
    )
  }
  for t in ft.results[:] {
    ctx.features.check_type(t, used=Some(ctx.used_features))
  }
  for t in ft.params[:] {
    ctx.features.check_type(t, used=Some(ctx.used_features))
  }
  for i = ft.params.length() - 1; i >= 0; i = i - 1 {
    current.pop(ft.params[i])
  }
  let params = if ft.params.is_empty() { Zero } else { FuncParams(idx) }
  let results = match ft.results.length() {
    0 => Zero
    1 => One(ft.results[0])
    _ => FuncResults(idx)
  }
  { params, results, }
}

///|
fn validate_block_signature(
  ctx : ValidationContext,
  current : OperandStack,
  bt : @types.BlockType,
) -> BlockSignature raise ValidationError {
  match bt {
    Empty => { params: Zero, results: Zero, }
    Value(t) => validate_value_block_signature(ctx, t)
    TypeIndex(idx) => validate_type_index_block_signature(ctx, current, idx)
    MultiValue(results) => {
      for t in results {
        validate_value_type(t, ctx.types, stack_switching=ctx.stack_switching)
      }
      if results.length() > 1 {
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
      let res_sig = match results.length() {
        0 => Zero
        1 => One(results[0])
        _ => AstBlock(bt, true)
      }
      { params: Zero, results: res_sig, }
    }
    InlineType(params, results) => {
      for t in results {
        validate_value_type(t, ctx.types, stack_switching=ctx.stack_switching)
      }
      for t in params {
        validate_value_type(t, ctx.types, stack_switching=ctx.stack_switching)
      }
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
      let param_sig = match params.length() {
        0 => Zero
        1 => One(params[0])
        _ => AstBlock(bt, false)
      }
      let res_sig = match results.length() {
        0 => Zero
        1 => One(results[0])
        _ => AstBlock(bt, true)
      }
      { params: param_sig, results: res_sig, }
    }
  }
}

///|
fn validate_scanned_block_signature(
  ctx : ValidationContext,
  current : OperandStack,
  bt : @parser.ScannedBlockType,
) -> BlockSignature raise ValidationError {
  match bt {
    Empty => { params: Zero, results: Zero, }
    Value(t) => validate_value_block_signature(ctx, t)
    TypeIndex(idx) => validate_type_index_block_signature(ctx, current, idx)
  }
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
#valtype
priv enum BlockExitKind {
  BlockExit
  LoopExit
  TryTableExit
  IfThenExit
  IfElseExit
}

///|
fn BlockExitKind::name(self : BlockExitKind) -> String {
  match self {
    BlockExit => "block exit"
    LoopExit => "loop exit"
    TryTableExit => "try_table exit"
    IfThenExit => "if-then exit"
    IfElseExit => "if-else exit"
  }
}

///|
#valtype
priv enum StreamControlTag {
  NoControl
  CtrlBlock
  CtrlLoop
  CtrlIf
  CtrlTryTable
  CtrlElse
  CtrlEnd
}

///|
fn StreamControlTag::name(self : StreamControlTag) -> String {
  match self {
    NoControl => "control"
    CtrlBlock => "block"
    CtrlLoop => "loop"
    CtrlIf => "if"
    CtrlTryTable => "try_table"
    CtrlElse => "else"
    CtrlEnd => "end"
  }
}

///|
/// Use the same single flat `OperandStack` worklist for raw and contextual AST
/// validation. A contextual error identifies the enclosing top-level instruction.
fn validate_expr(
  ctx : ValidationContext,
  stack : OperandStack,
  instrs : ArrayView[@types.Instruction],
  func_idx? : Int32,
) -> Unit raise ValidationError {
  let tasks : Array[ValidationTask] = [Sequence(instrs, true)]
  let mut instr_offset = 0
  try {
    while tasks.pop() is Some(task) {
      match task {
        Sequence(sequence, is_top_level) => {
          let record_offset = func_idx is Some(_) && is_top_level
          let sequence_offset = instrs.length() - sequence.length()
          for index, instr in sequence {
            if record_offset {
              instr_offset = sequence_offset + index
            }
            ctx.features.check_instruction(instr, used=Some(ctx.used_features))
            let (bt, body, alternative, kind, exit_kind) = match instr {
              Block(bt, body) => (bt, body, None, BlockLabel, BlockExit)
              Loop(bt, body) => (bt, body, None, LoopLabel, LoopExit)
              If(bt, body, other) => {
                stack.pop(I32)
                (bt, body, Some(other), BlockLabel, IfThenExit)
              }
              TryTable(bt, _, body) =>
                (bt, body, None, BlockLabel, TryTableExit)
              _ => {
                validate_leaf_instr(ctx, stack, instr)
                continue
              }
            }
            let (outer_base, outer_polymorphic) = stack.frame_state()
            let sig = validate_block_signature(ctx, stack, bt)
            // Catch targets refer to the enclosing labels, before entering the try.
            if instr is TryTable(_, handlers, _) {
              validate_catch_handlers(ctx, handlers[:])
            }
            let inner_base = stack.enter_frame()
            let saved_mark = ctx.local_init_undo.length()
            ctx.labels.push(
              match kind {
                BlockLabel => sig.results
                LoopLabel => sig.params
              },
            )
            if index + 1 < sequence.length() {
              tasks.push(Sequence(sequence[index + 1:], is_top_level))
            }
            tasks.push(ExitControl(outer_base, outer_polymorphic, sig.results))
            if alternative is Some(other) {
              tasks.push(
                FinishBranch(inner_base, sig.results, saved_mark, IfElseExit),
              )
              tasks.push(StartElseBranch(inner_base, sig.params, other[:]))
            }
            sig.params.push_all(ctx, stack)
            tasks.push(
              FinishBranch(inner_base, sig.results, saved_mark, exit_kind),
            )
            tasks.push(Sequence(body[:], false))
            break
          }
        }
        StartElseBranch(inner_base, params, other) => {
          stack.reset_frame(inner_base)
          params.push_all(ctx, stack)
          tasks.push(Sequence(other, false))
        }
        FinishBranch(inner_base, results, saved_mark, exit_kind) => {
          stack.check_height(results.length(ctx), exit_kind.name())
          results.pop_all(ctx, stack)
          stack.truncate_frame(inner_base)
          // Each branch starts with the enclosing definite-initialization state.
          ctx.rewind_local_init(saved_mark)
        }
        ExitControl(outer_base, outer_polymorphic, results) => {
          ctx.labels.truncate(ctx.labels.length() - 1)
          stack.exit_frame(outer_base, outer_polymorphic)
          results.push_all(ctx, stack)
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
#valtype
priv enum ValidationTask {
  Sequence(ArrayView[@types.Instruction], Bool)
  StartElseBranch(Int32, LabelTypes, ArrayView[@types.Instruction])
  FinishBranch(Int32, LabelTypes, Int32, BlockExitKind)
  ExitControl(Int32, Bool, LabelTypes)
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
    let expected = ctx.resolve_label_types(label)
    let expected_len = expected.length(ctx)
    let params = match tag {
      Some(index) => ctx.exception_tag_type(index).params
      None => []
    }
    let arity = params.length() + (if carries_ref { 1 } else { 0 })
    if arity != expected_len {
      let supplied = match handler {
        Catch(_, _) => "tag has \{params.length()} params"
        CatchRef(_, _) => "tag has \{params.length()} params + exnref"
        CatchAll(_) => "provides 0 values"
        CatchAllRef(_) => "provides 1 value (exnref)"
      }
      raise TypeMismatch(
        "\{name} handler arity mismatch: \{supplied}, label expects \{expected_len}",
      )
    }
    for i, param in params[:] {
      let expected_ty = expected.at(ctx, i)
      if !ctx.subtyping_ctx.value_type_subtype(param, expected_ty) {
        raise TypeMismatch(
          "\{name} handler type mismatch: tag param \{i} has type \{param}, label expects \{expected_ty}",
        )
      }
    }
    if carries_ref {
      let expected_ty = expected.at(ctx, params.length())
      if !ctx.subtyping_ctx.value_type_subtype(ExnRef, expected_ty) {
        raise TypeMismatch(
          "\{name} handler type mismatch: exception reference cannot enter label type \{expected_ty}",
        )
      }
    }
  }
}

///|
#valtype
priv struct FlatStreamFrame {
  outer_base : Int32
  inner_base : Int32
  outer_polymorphic : Bool
  params : LabelTypes
  results : LabelTypes
  init_undo_mark : Int32
  exit_kind : BlockExitKind
  is_if : Bool
  seen_else : Bool
}

///|
/// Validate a single function body directly from a `@parser` instruction stream
/// without allocating `@types.Instruction` AST slices, per-block `OperandStack`s,
/// `local_init` copies, or `StreamControlFrame` heap objects.
fn validate_streamed_function(
  func_ctx : ValidationContext,
  stack : OperandStack,
  frames : Array[FlatStreamFrame],
  func_type : @types.FuncType,
  declared_locals : ArrayView[@types.ValueType],
  stream : (
    (@parser.ScannedFastControlOp) -> Unit raise Error,
    (@parser.ScannedFastLeaf) -> Unit raise Error,
  ) -> Unit raise Error,
  format_last_leaf : () -> String,
  func_idx~ : Int32? = None,
  body_index : Int32,
  effects : Ref[@function_effects.FunctionEffectCollector?],
  mutated_tables : FixedArray[Bool],
  cont_gc_type_mask : FixedArray[Bool],
  uses_cont_gc : Ref[Bool],
  units : Ref[Int64],
  max_depth : Ref[Int32],
) -> Unit raise Error {
  units.val += declared_locals.length().to_int64()
  reset_function_validation_context(
    func_ctx, func_type, declared_locals, func_idx,
  )
  stack.reset()
  frames.clear()
  // As in the decoded traversal, count the outer try_table but skip its body.
  let mut try_table_depth = 0
  if effects.val is Some(collector) {
    collector.begin_body()
  }
  let mut top_instr_offset = -1
  let mut current_ctrl_tag = NoControl
  let mut current_leaf_text = ""

  fn wrap_validation_error(err : ValidationError) -> ValidationError {
    match err {
      DisabledFeature(name, None) if func_idx is Some(index) => {
        let off = if top_instr_offset >= 0 { top_instr_offset } else { 0 }
        let text = if !current_leaf_text.is_empty() {
          current_leaf_text
        } else {
          current_ctrl_tag.name()
        }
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
            if !current_leaf_text.is_empty() {
              details = details.with_instruction(current_leaf_text)
            } else if !(current_ctrl_tag is NoControl) {
              details = details.with_instruction(current_ctrl_tag.name())
            }
            WithContext(details)
          }
          None => other
        }
    }
  }

  stream(
    fn(control_op) raise Error {
      try {
        match control_op {
          Block(bt) | Loop(bt) | If(bt) | TryTable(bt, _) => {
            let (ctrl_tag, is_loop, exit_kind, is_if) = match control_op {
              Block(_) => (CtrlBlock, false, BlockExit, false)
              Loop(_) => (CtrlLoop, true, LoopExit, false)
              If(_) => (CtrlIf, false, IfThenExit, true)
              TryTable(_, _) => (CtrlTryTable, false, TryTableExit, false)
              _ => (CtrlBlock, false, BlockExit, false)
            }
            current_ctrl_tag = ctrl_tag
            if frames.is_empty() {
              top_instr_offset += 1
            }
            units.val += 1L
            let next_depth = frames.length() + 1
            if try_table_depth == 0 && effects.val is Some(collector) {
              let is_try_table = control_op is TryTable(_, _)
              if !collector.visit_control(body_index, is_try_table~) {
                effects.val = None
              }
              if is_try_table {
                try_table_depth = next_depth
              }
            }
            if next_depth > max_depth.val {
              max_depth.val = next_depth
            }
            let (outer_base, outer_polymorphic) = stack.frame_state()
            if is_if {
              stack.pop(I32)
            } else if control_op is TryTable(_, handlers) {
              units.val += handlers.length().to_int64()
              require_feature(
                func_ctx.features.exceptions,
                "exceptions",
                used=Some(func_ctx.used_features),
                bit=FEATURE_BIT_EXCEPTIONS,
              )
            }
            let sig = validate_scanned_block_signature(func_ctx, stack, bt)
            if control_op is TryTable(_, handlers) {
              validate_catch_handlers(func_ctx, handlers[:])
            }
            let inner_base = stack.enter_frame()
            let init_undo_mark = func_ctx.local_init_undo.length()
            func_ctx.labels.push(if is_loop { sig.params } else { sig.results })
            frames.push({
              outer_base,
              inner_base,
              outer_polymorphic,
              params: sig.params,
              results: sig.results,
              init_undo_mark,
              exit_kind,
              is_if,
              seen_else: false,
            })
            sig.params.push_all(func_ctx, stack)
          }
          Else => {
            current_ctrl_tag = CtrlElse
            let last_idx = frames.length() - 1
            let frame = frames[last_idx]
            stack.check_height(frame.results.length(func_ctx), "if-then exit")
            frame.results.pop_all(func_ctx, stack)
            stack.reset_frame(frame.inner_base)
            func_ctx.rewind_local_init(frame.init_undo_mark)
            frames[last_idx] = {
              ..frame,
              seen_else: true,
              exit_kind: IfElseExit,
            }
            frame.params.push_all(func_ctx, stack)
          }
          End => {
            if frames.length() == try_table_depth {
              try_table_depth = 0
            }
            current_ctrl_tag = CtrlEnd
            let last_idx = frames.length() - 1
            let frame = frames[last_idx]
            frames.truncate(last_idx)
            let results_len = frame.results.length(func_ctx)
            stack.check_height(results_len, frame.exit_kind.name())
            frame.results.pop_all(func_ctx, stack)
            stack.truncate_frame(frame.inner_base)
            if frame.is_if && !frame.seen_else {
              stack.reset_frame(frame.inner_base)
              frame.params.push_all(func_ctx, stack)
              stack.check_height(results_len, "if-else exit")
              frame.results.pop_all(func_ctx, stack)
              stack.truncate_frame(frame.inner_base)
            }
            func_ctx.rewind_local_init(frame.init_undo_mark)
            func_ctx.labels.truncate(func_ctx.labels.length() - 1)
            stack.exit_frame(frame.outer_base, frame.outer_polymorphic)
            frame.results.push_all(func_ctx, stack)
          }
        }
      } catch {
        err => raise wrap_validation_error(err)
      }
    },
    fn(leaf) raise Error {
      if try_table_depth == 0 &&
        effects.val is Some(collector) &&
        !collector.visit_fast_leaf(body_index, leaf) {
        effects.val = None
      }
      if frames.is_empty() {
        top_instr_offset += 1
      }
      units.val += 1L
      validate_fast_leaf(
        func_ctx, stack, leaf, mutated_tables, cont_gc_type_mask, uses_cont_gc, units,
      ) catch {
        err => {
          if func_idx is Some(_) {
            current_leaf_text = match leaf {
              Fallback(instr) => instr.to_string()
              _ => format_last_leaf()
            }
          }
          raise wrap_validation_error(err)
        }
      }
    },
  )

  verify_function_return_stack(stack, func_type, func_idx)
  if effects.val is Some(collector) {
    collector.finish_body(body_index)
  }
}
