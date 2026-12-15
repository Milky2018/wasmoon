///|
#derive(Debug)
priv enum ExecutionKind {
  BlockControl
  LoopControl
  TryControl(ReadOnlyArray[@types.CatchHandler])
  FunctionControl(@runtime.ModuleInstance, Int32, Int32)
}

///|
/// A structured instruction sequence and its exit action. Function entries
/// share the same stack, so call, branch, exception and resume all unwind here.
#derive(Debug)
priv struct ExecutionFrame {
  body : ReadOnlyArray[@types.Instruction]
  ops : ReadOnlyArray[@runtime.InterpreterOp]
  heat : Heat?
  mut ip : Int32
  kind : ExecutionKind
  arity : Int32
  height : Int32
}

///|
fn ExecContext::check_control_capacity(self : ExecContext) -> Unit raise {
  if self.execution.length() >= self.store.interpreter_limits.max_controls {
    raise @runtime.RuntimeError::StackOverflow
  }
}

///|
fn ExecContext::enter_control(
  self : ExecContext,
  bt : @types.BlockType,
  code : @runtime.InterpreterCode,
  kind : ExecutionKind,
) -> Unit raise {
  self.check_control_capacity()
  let arity = self.block_arity(bt)
  let params = self.block_param_arity(bt)
  let height = self.stack.size() - params
  self.stack.reserve_control()
  self.push_label(
    kind is LoopControl,
    if kind is LoopControl {
      params
    } else {
      arity
    },
  )
  let heat = self.execution[self.execution.length() - 1].heat
  self.execution.push({
    body: code.source,
    ops: code.decode(),
    heat,
    ip: 0,
    kind,
    arity,
    height,
  })
  if !self.running {
    self.run_execution()
  }
}

///|
fn ExecContext::enter_function(
  self : ExecContext,
  instance : @runtime.ModuleInstance,
  code : @types.FunctionCode,
  args : Array[@types.Value],
  arity : Int32,
  address : Int32,
) -> Unit raise {
  self.check_cancellation()
  let heat = if self.tiering is Some(tier) {
    guard self.enter_tier(tier, instance, address, code.body.length(), args)
      is Some(heat) else {
      return
    }
    Some(heat)
  } else {
    None
  }
  self.check_control_capacity()
  if self.frames.length() >= self.store.interpreter_limits.max_frames {
    raise @runtime.RuntimeError::CallStackExhausted
  }
  // Check combined counts before addition and reserve bytes before allocation.
  if args.length() >
    self.store.interpreter_limits.max_values - code.locals.length() {
    raise @runtime.RuntimeError::CallStackExhausted
  }
  let count = args.length() + code.locals.length()
  self.stack.reserve_frame(count) catch {
    StackOverflow => raise @runtime.RuntimeError::CallStackExhausted
    error => raise error
  }
  errdefer self.stack.release_frame(count)
  self.stack.reserve_control()
  errdefer self.stack.release_control()
  let locals = args.copy()
  for typ in code.locals {
    locals.push(
      match typ {
        I32 => I32(0)
        I64 => I64(0L)
        F32 => F32(0.0)
        F64 => F64(0.0)
        V128 => V128(Bytes::make(16, b'\x00'))
        _ => Null
      },
    )
  }
  let saved = self.instance
  self.push_frame(Frame(-1, locals, arity))
  self.instance = instance
  self.push_label(false, arity)
  let program = self.store.interpreter_code(address)
  self.execution.push({
    body: program.source,
    ops: program.decode(),
    heat,
    ip: 0,
    kind: FunctionControl(saved, locals.length(), address),
    arity,
    height: self.stack.size(),
  })
}

///|
fn ExecContext::finish_execution_frame(
  self : ExecContext,
  frame : ExecutionFrame,
  result : ExecBlockResult,
) -> Unit raise {
  self.stack.release_control()
  match frame.kind {
    BlockControl | LoopControl =>
      self.finish_block_control(result, frame.arity, frame.height)
    TryControl(handlers) => {
      self.finish_try_table(result, handlers, frame.height)
      if result is ExecBlockCompleted {
        self.finish_result_stack(frame.height, frame.arity)
      }
    }
    FunctionControl(saved, locals, _) => {
      let caller = self.instance
      self.pop_label()
      self.pop_frame()
      self.stack.release_frame(locals)
      self.instance = saved
      match result {
        ExecBlockCompleted | ExecBlockRaised(Return) =>
          self.finish_result_stack(frame.height, frame.arity)
        ExecBlockRaised(BranchWith(0, values)) => {
          self.restore_stack_to(frame.height)
          for value in values {
            self.stack.push(value)
          }
        }
        ExecBlockRaised(TailCall(address, function, args, arity)) => {
          self.restore_stack_to(frame.height)
          match function {
            WasmFunc(code) => {
              let owner = self.store.get_func_owner(address).unwrap_or(caller)
              self.enter_function(owner, code, args, arity, address)
            }
            HostFunc(_) | ThrowingHostFunc(_) =>
              self.invoke_host_func(address, function, caller, args)
            AsyncHostFunc(host) =>
              self.invoke_async_host_func(address, host, caller, args)
          }
        }
        ExecBlockRaised(error) => {
          self.restore_stack_to(frame.height)
          raise error
        }
      }
    }
  }
}

///|
/// Drain the execution stack without recursive guest calls or closure chains.
fn ExecContext::run_execution(
  self : ExecContext,
  initial_error~ : Error? = None,
) -> Unit raise {
  self.running = true
  defer {
    self.running = false
  }
  let mut pending = initial_error
  if initial_error is Some(error) {
    self.capture_failure(error) |> ignore
  }
  while self.execution.length() > 0 {
    let frame = self.execution[self.execution.length() - 1]
    let result = try {
      if pending is Some(error) {
        pending = None
        if frame.kind is LoopControl && error is BranchWith(0, values) {
          self.restore_stack_to(frame.height)
          for value in values {
            self.stack.push(value)
          }
          self.restart_loop(frame)
        } else {
          self.execution.pop() |> ignore
          self.finish_execution_frame(frame, ExecBlockRaised(error))
        }
      } else if frame.ip == frame.body.length() {
        self.execution.pop() |> ignore
        self.finish_execution_frame(frame, ExecBlockCompleted)
      } else {
        self.dispatch(frame)
      }
    } catch {
      ExecutionSuspended => raise ExecutionSuspended
      error => Some(self.capture_failure(error))
    } noraise {
      _ => None
    }
    pending = result
  }
  if pending is Some(error) {
    raise error
  }
}

///|
fn ExecContext::resume_execution(
  self : ExecContext,
  action : ResumeAction,
) -> Unit raise {
  // A resumed operation may enqueue guest work or raise into an enclosing
  // exception handler. It must not recursively enter another dispatcher.
  self.running = true
  let error = try (action.run)(self) catch {
    ExecutionSuspended => {
      self.running = false
      raise ExecutionSuspended
    }
    error => Some(error)
  } noraise {
    _ => None
  }
  self.running = false
  (action.cancel)()
  self.run_execution(initial_error=error)
}

///|
/// A validated fallthrough already has precisely its result slots. Only early
/// returns or branches with discarded operands require moving the results.
fn ExecContext::finish_result_stack(
  self : ExecContext,
  height : Int32,
  arity : Int32,
) -> Unit raise {
  if self.stack.size() == height + arity {
    return
  }
  let values = self.stack.pop_n(arity)
  self.restore_stack_to(height)
  for value in values {
    self.stack.push(value)
  }
}
