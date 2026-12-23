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
  body : ArrayView[@types.Instruction]
  mut ip : Int32
  kind : ExecutionKind
  arity : Int32
  branch_arity : Int32 // Loops take parameters on a branch and produce results on exit.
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
  body : ArrayView[@types.Instruction],
  kind : ExecutionKind,
) -> Unit raise {
  self.check_control_capacity()
  let arity = self.block_arity(bt)
  let params = self.block_param_arity(bt)
  let height = self.stack.size() - params
  self.stack.reserve_control()
  self.execution.push({
    body,
    ip: 0,
    kind,
    arity,
    branch_arity: if kind is LoopControl {
      params
    } else {
      arity
    },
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
  self.frames.push(Frame(locals))
  self.instance = instance
  self.execution.push({
    body: code.body,
    ip: 0,
    kind: FunctionControl(saved, locals.length(), address),
    arity,
    branch_arity: arity,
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
      self.frames.pop() |> ignore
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
          frame.ip = 0
          self.check_cancellation()
        } else {
          self.execution.pop() |> ignore
          self.finish_execution_frame(frame, ExecBlockRaised(error))
        }
      } else if frame.ip == frame.body.length() {
        self.execution.pop() |> ignore
        self.finish_execution_frame(frame, ExecBlockCompleted)
      } else {
        if self.cooperative {
          if self.instructions_left == 0 {
            self.check_cancellation(charge=false)
            self.instructions_left = self.cooperative_quantum
            self.set_base_resume_action(CooperativeYield, fn(_) { () })
            raise ExecutionSuspended
          }
          self.instructions_left -= 1
        }
        let instruction = frame.body[frame.ip]
        frame.ip += 1
        self.exec_instr(instruction)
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
