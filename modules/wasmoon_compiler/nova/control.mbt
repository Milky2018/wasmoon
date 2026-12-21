///|
priv struct Control {
  mut body : ReadOnlyArray[@types.Instruction]
  mut cursor : Int32
  mut alternative : (Int32, ReadOnlyArray[@types.Instruction])?
  base : Int32
  params : Array[@native.ValueType]
  results : Array[@native.ValueType]
  header : (Int32, Int32, Int32)?
  ordinal : Int32
  mut osr_label : Int32?
  handler : Int32?
  end_label : Int32
  mut incoming : Bool
}

///|
priv struct Compiler {
  ctx : Context
  cache : CacheState
  frames : Array[Control]
  index : Int32
  budget : Int32?
  incoming : Int32
  mut osr : Map[(Int32, Int32), @types.FuncType]?
  slow_paths : Array[OsrExit]
  osr_signatures : Map[Array[@types.ValueType], @types.FuncType?]
  mut condition : @x64.RawCondition?
  mut handlers : Int32
  mut live : Bool
  mut ordinal : Int32
}

///|
fn Compiler::enter(
  self : Compiler,
  body : ReadOnlyArray[@types.Instruction],
  params : Array[@native.ValueType],
  results : Array[@native.ValueType],
  handler? : Int32,
  loop_~ : Bool = false,
  else_? : ReadOnlyArray[@types.Instruction],
) -> Unit {
  let cache = self.cache
  let out = cache.out
  let skip = if else_ is Some(_) { self.false_condition() } else { RawEq }
  if loop_ || else_ is Some(_) {
    // A cancellation poll is a call and clobbers all local registers.
    cache.sync(keep_locals=loop_ && self.ctx.poll is None)
  }
  let alternative = match else_ {
    Some(no) => {
      let label = out.label()
      out.jump(label, cond=skip)
      Some((label, no))
    }
    None => None
  }
  let header = if loop_ {
    // Also seed the leading local.get operands on first entry, so a
    // parameter or zero-initialized accumulator can stay in its register.
    if self.ctx.poll is None {
      let mut mask = cache.dirty
      for op in body {
        guard op is LocalGet(i) else { break }
        if cache.locals[i + 1] is Slot(slot) && cache.can_cache(slot) {
          mask = mask | (1 << slot)
        }
      }
      cache.merge_locals(mask)
      cache.dirty = mask
    }
    let label = out.label()
    out.bind(label)
    let start = out.pc()
    if self.ctx.poll is Some(poll) {
      cache.poll(poll)
    }
    Some((label, start, cache.dirty))
  } else {
    None
  }
  if handler is Some(_) {
    self.handlers += 1
  }
  self.frames.push({
    body,
    cursor: 0,
    alternative,
    base: cache.stack.length() - params.length(),
    params,
    results,
    header,
    ordinal: self.ordinal,
    osr_label: None,
    handler,
    end_label: out.label(),
    incoming: false,
  })
}

///|
fn Compiler::end_block(self : Compiler, f : Control) -> Unit {
  let cache = self.cache
  if f.handler is Some(id) {
    self.handlers -= 1
    if self.live {
      cache.sync()
    }
    cache.out.bind(f.end_label)
    self.live = self.live || f.incoming
    if self.live {
      cache.restore(f.base, f.results)
      self.helper(ExceptionTryEnd, [Imm(id)])
    }
    ignore(self.frames.pop())
    return
  }
  if f.alternative is None && !f.incoming {
    cache.out.bind(f.end_label)
    ignore(self.frames.pop())
    return
  }
  if self.live {
    cache.sync()
  }
  if f.alternative is Some((label, no)) {
    if self.live {
      cache.out.jump(f.end_label)
      f.incoming = true
    }
    cache.out.bind(label)
    f.alternative = None
    f.body = no
    f.cursor = 0
    self.live = true
    cache.restore(f.base, f.params)
  } else {
    cache.out.bind(f.end_label)
    self.live = self.live || f.incoming
    if self.live {
      cache.restore(f.base, f.results)
    }
    self.frames.pop() |> ignore
  }
}

///|
fn Compiler::sync_branch(self : Compiler, depth : Int32) -> Unit {
  let dest = self.frames[self.frames.length() - 1 - depth]
  // Handler cleanup calls helpers. Both paths must agree on stack homes.
  self.cache.sync(keep_locals=dest.header is Some(_) && self.handlers == 0)
}

///|
fn Compiler::branch(self : Compiler, depth : Int32) -> Unit raise Error {
  self.close_handlers(depth)
  let dest = self.frames[self.frames.length() - 1 - depth]
  match dest.header {
    Some((loop_, start, mask)) => {
      self.cache.merge_locals(mask)
      self.cache.transfer(dest.base, dest.params.length())
      self.debit(
        loop_header=start,
        osr=self.osr_label(depth, dest, loop_, mask),
      )
      self.cache.out.jump(loop_)
    }
    None => {
      self.cache.transfer(dest.base, dest.results.length())
      dest.incoming = true
      self.cache.out.jump(dest.end_label)
    }
  }
}

///|
fn value_kind(ty : @types.ValueType) -> @native.ValueType {
  match ty {
    I32 | I64 | F32 | F64 => I64
    V128 => V128
    _ => GcRef64
  }
}

///|
fn Context::arity(
  self : Context,
  ty : @types.BlockType,
) -> (Array[@native.ValueType], Array[@native.ValueType]) {
  match ty {
    Empty => ([], [])
    Value(t) => ([], [value_kind(t)])
    MultiValue(ts) => ([], ts[:].map(value_kind))
    InlineType(p, r) => (p[:].map(value_kind), r[:].map(value_kind))
    TypeIndex(i) => {
      let ft = self.module_.validated_func_type_at(i)
      (ft.params[:].map(value_kind), ft.results[:].map(value_kind))
    }
  }
}

///|
pub fn Context::compile_function(
  self : Context,
  index : Int32,
  budget~ : Int32? = None,
  mutable_callee~ : ((Int32) -> Bool)? = None,
  sources~ : Array[@types.InstructionSource] = [],
  osr~ : Map[(Int32, Int32), @types.FuncType]? = None,
) -> (@obj.UnlinkedCodeObject, Int32) raise Error {
  guard index >= self.imports && index < self.signatures.length() else {
    raise CompileError("expected a defined function")
  }
  let code = self.module_.codes[index - self.imports]
  let (plan, sig) = self.plan(index)
  let out = Asm::new(self.arm, mutable_callee~)
  let cache = CacheState::new(
    out,
    sig.params,
    code.locals,
    plan.result_area_size > 0,
  )
  guard cache.base <= 4096 else { raise CompileError("too many locals") }
  cache.enter(plan)
  if self.poll is Some(poll) {
    cache.poll(poll)
    guard cache.peak <= 4096 else {
      raise CompileError("entry frame too large")
    }
  }
  let c : Compiler = {
    ctx: self,
    cache,
    frames: [],
    condition: None,
    handlers: 0,
    live: true,
    ordinal: 0,
    index,
    budget,
    incoming: plan.stack_size,
    osr: if budget is Some(_) && !cache.locals.iter().any(loc => loc is Root(_)) {
      osr
    } else {
      None
    },
    slow_paths: [],
    osr_signatures: {},
  }
  c.enter(code.body, [], sig.results)
  let symbol = "wasm.func.\{index}"
  while !c.frames.is_empty() {
    let frame = c.frames[c.frames.length() - 1]
    if frame.cursor == frame.body.length() {
      c.end_block(frame)
      continue
    }
    let op = frame.body[frame.cursor]
    frame.cursor += 1
    c.ordinal += 1
    c.check_osr(op)
    if !c.live {
      // Count nested instructions for diagnostics even in dead regions.
      match op {
        Block(_, body) | Loop(_, body) | TryTable(_, _, body) =>
          c.ordinal += c.count_dead(body)
        If(_, yes, no) => c.ordinal += c.count_dead(yes) + c.count_dead(no)
        _ => ()
      }
      continue
    }
    let byte_offset = sources
      .get(c.ordinal - 1)
      .map(s => s.byte_offset.to_int64())
    let source = @native.SourceLocation(symbol, c.ordinal, 1, byte_offset~)
    out.source = Some(source)
    let start = out.pc()
    c.emit(op) catch {
      ExperimentalInstruction(_, _) as e => raise e
      e => raise CompileError("instruction \{c.ordinal}: \{e}")
    }
    if out.pc() > start {
      out.sources.push(SourceSite(start, source, length=out.pc() - start))
    }
    guard cache.peak <= 4096 else {
      raise CompileError("frame too large at instruction \{c.ordinal}")
    }
  }
  if c.live {
    c.debit()
    cache.leave(plan)
  }
  c.emit_osr()
  let (obj, bytes) = out.finish((cache.peak * 8 + 15) / 16 * 16)
  (obj, bytes)
}

///|
fn Compiler::count_dead(
  self : Compiler,
  body : ReadOnlyArray[@types.Instruction],
) -> Int32 {
  let pending = [body]
  let mut n = 0
  while pending.pop() is Some(ops) {
    n += ops.length()
    for op in ops {
      self.check_osr(op)
      match op {
        Loop(_, b) | Block(_, b) | TryTable(_, _, b) => pending.push(b)
        If(_, yes, no) => {
          pending.push(yes)
          pending.push(no)
        }
        _ => ()
      }
    }
  }
  n
}

///|
pub(all) suberror ExperimentalInstruction {
  ExperimentalInstruction(Int32, @types.Instruction)
}

///|
priv suberror CompileError {
  CompileError(String)
}

///|
impl Show for CompileError with fn output(self, logger) {
  let CompileError(message) = self
  logger.write_string(message)
}
