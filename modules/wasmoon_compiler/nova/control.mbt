///|
priv struct Control {
  mut body : ReadOnlyArray[@types.Instruction]
  mut cursor : Int32
  mut alternative : (Int32, ReadOnlyArray[@types.Instruction])?
  base : Int32
  params : Int32
  results : Int32
  header : (Int32, Int32)?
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
  mut live : Bool
  mut ordinal : Int32
}

///|
fn Compiler::enter(
  self : Compiler,
  body : ReadOnlyArray[@types.Instruction],
  params : Int32,
  results : Int32,
  loop_~ : Bool = false,
  else_? : ReadOnlyArray[@types.Instruction],
) -> Unit {
  let cache = self.cache
  let out = cache.out
  if else_ is Some(_) {
    cache.take(0)
  }
  cache.sync()
  let alternative = match else_ {
    Some(no) => {
      let label = out.label()
      out.test_zero(0)
      out.jump(label, cond=RawEq)
      Some((label, no))
    }
    None => None
  }
  let header = if loop_ {
    let label = out.label()
    out.bind(label)
    let start = out.pc()
    if self.ctx.poll is Some(poll) {
      out.poll(poll)
    }
    Some((label, start))
  } else {
    None
  }
  self.frames.push({
    body,
    cursor: 0,
    alternative,
    base: cache.stack.length() - params,
    params,
    results,
    header,
    end_label: out.label(),
    incoming: false,
  })
}

///|
fn Compiler::end_block(self : Compiler, f : Control) -> Unit {
  let cache = self.cache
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
    cache.restore(f.base + f.params)
  } else {
    cache.out.bind(f.end_label)
    self.live = self.live || f.incoming
    if self.live {
      cache.restore(f.base + f.results)
    }
    self.frames.pop() |> ignore
  }
}

///|
fn Compiler::branch(self : Compiler, depth : Int32) -> Unit {
  let dest = self.frames[self.frames.length() - 1 - depth]
  match dest.header {
    Some((loop_, start)) => {
      self.cache.transfer(dest.base, dest.params)
      self.debit(loop_header=start)
      self.cache.out.jump(loop_)
    }
    None => {
      self.cache.transfer(dest.base, dest.results)
      dest.incoming = true
      self.cache.out.jump(dest.end_label)
    }
  }
}

///|
fn Context::arity(self : Context, ty : @types.BlockType) -> (Int32, Int32) {
  match ty {
    Empty => (0, 0)
    Value(_) => (0, 1)
    MultiValue(ts) => (0, ts.length())
    InlineType(p, r) => (p.length(), r.length())
    TypeIndex(i) => {
      let ft = self.module_.validated_func_type_at(i)
      (ft.params.length(), ft.results.length())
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
) -> (@obj.UnlinkedCodeObject, Int32) raise Error {
  guard index >= self.imports && index < self.signatures.length() else {
    raise CompileError("expected a defined function")
  }
  let code = self.module_.codes[index - self.imports]
  let plan = self.plan(index)
  for ty in code.locals {
    guard ty is I32 || ty is I64 || ty is F32 || ty is F64 else {
      raise CompileError("unsupported local type")
    }
  }
  let out = Asm::new(self.arm, mutable_callee~)
  let cache = CacheState::new(
    out,
    plan.arguments.length() -
    1 +
    code.locals.length() +
    (if plan.result_area_size > 0 { 1 } else { 0 }),
  )
  guard cache.base <= 4096 else { raise CompileError("too many locals") }
  cache.enter(plan)
  if self.poll is Some(poll) {
    out.poll(poll)
  }
  let c : Compiler = {
    ctx: self,
    cache,
    frames: [],
    live: true,
    ordinal: 0,
    index,
    budget,
    incoming: plan.stack_size,
  }
  c.enter(code.body, 0, plan.results.length())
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
    if !c.live {
      // Count nested instructions for diagnostics even in dead regions.
      match op {
        Block(_, body) | Loop(_, body) | TryTable(_, _, body) =>
          c.ordinal += count_dead(body)
        If(_, yes, no) => c.ordinal += count_dead(yes) + count_dead(no)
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
  let (obj, bytes) = out.finish((cache.peak * 8 + 15) / 16 * 16)
  (obj, bytes)
}

///|
fn count_dead(body : ReadOnlyArray[@types.Instruction]) -> Int32 {
  let pending = [body]
  let mut n = 0
  while pending.pop() is Some(ops) {
    n += ops.length()
    for op in ops {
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
priv suberror CompileError {
  CompileError(String)
}

///|
impl Show for CompileError with fn output(self, logger) {
  let CompileError(message) = self
  logger.write_string(message)
}
