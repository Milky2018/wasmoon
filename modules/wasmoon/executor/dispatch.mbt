///|
fn ExecContext::restart_loop(
  self : ExecContext,
  frame : ExecutionFrame,
) -> Unit raise {
  frame.ip = 0
  self.check_cancellation()
  if frame.heat is Some(heat) && heat.remaining > 0 {
    heat.remaining -= 1
  }
  // TODO(OSR): Transfer the live slots at this backedge to a compiled loop
  // entry. Until then only subsequent function calls can change tiers.
}

///|
fn ExecContext::branch(self : ExecContext, depth : Int32) -> Unit raise {
  let arity = self.get_branch_arity(depth)
  if depth == 0 {
    let frame = self.execution[self.execution.length() - 1]
    if frame.kind is LoopControl && self.stack.size() == frame.height + arity {
      self.restart_loop(frame)
      return
    }
  }
  raise BranchWith(depth, self.stack.pop_n(arity))
}

///|
fn read_i32(
  frame : @runtime.Frame,
  index : Int32,
) -> Int32 raise @runtime.RuntimeError {
  guard frame.get_local(index) is I32(n) else { raise TypeMismatch }
  n
}

///|
fn ExecContext::dispatch(
  self : ExecContext,
  frame : ExecutionFrame,
) -> Unit raise {
  while frame.ip < frame.body.length() {
    if self.cooperative {
      if self.instructions_left == 0 {
        self.check_cancellation(charge=false)
        self.instructions_left = self.cooperative_quantum
        self.set_base_resume_action(CooperativeYield, fn(_) { () })
        raise ExecutionSuspended
      }
      self.instructions_left -= 1
    }
    let pc = frame.ip
    let op = frame.ops[pc]
    frame.ip += 1
    if op is I32Chain(first, steps, dest, keep) {
      let extra = 2 * steps.length() + (if dest >= 0 { 1 } else { 0 })
      // Near a quantum or stack limit, dispatch the original operations
      // individually to preserve the precise yield position or trap.
      if (!self.cooperative || self.instructions_left >= extra) &&
        self.stack.can_stage_pair() {
        let locals = self.get_frame()
        let mut acc = read_i32(locals, first)
        for step in steps {
          let b = if step.is_local {
            read_i32(locals, step.operand)
          } else {
            step.operand
          }
          acc = match step.op {
            Add => acc + b
            Sub => acc - b
            Mul => acc * b
            And => acc & b
            Or => acc | b
            Xor => acc ^ b
            Shl => acc << (b & 31)
            ShrS => acc >> (b & 31)
            ShrU => (acc.reinterpret_as_uint() >> (b & 31)).reinterpret_as_int()
          }
        }
        frame.ip += extra
        if self.cooperative {
          self.instructions_left -= extra
        }
        let result = @types.Value::I32(acc)
        if dest >= 0 {
          locals.set_local(dest, result)
        }
        if keep {
          self.stack.push(result)
        }
        continue
      }
    }
    match op {
      Branch(depth, conditional) =>
        if !conditional || self.stack.pop_i32() != 0 {
          self.branch(depth)
        }
      Literal(value) => self.stack.push(value)
      ReadSlot(i) => self.stack.push(self.get_frame().get_local(i))
      WriteSlot(i, keep) => {
        let value = if keep { self.stack.peek() } else { self.stack.pop() }
        self.get_frame().set_local(i, value)
      }
      Numeric32 => self.exec_i32_numeric(frame.body[pc])
      Numeric64 => self.exec_i64_numeric(frame.body[pc])
      _ => {
        self.exec_instr(frame.body[pc], op)
        break
      }
    }
  }
}
