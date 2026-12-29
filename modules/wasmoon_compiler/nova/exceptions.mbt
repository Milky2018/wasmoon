///|
/// A branch to the end of a try executes its normal cleanup. Branches past
/// it and tail calls unlink intervening handlers before leaving the frame.
fn Compiler::close_handlers(self : Compiler, depth : Int32) -> Unit {
  if self.handlers == 0 {
    return
  }
  for i in 0..<depth {
    if self.frames[self.frames.length() - 1 - i].handler is Some(id) {
      self.helper(ExceptionTryEnd, [Imm(id)])
    }
  }
}

///|
fn Compiler::try_table(
  self : Compiler,
  t : @types.BlockType,
  handlers : ReadOnlyArray[@types.CatchHandler],
  body : ReadOnlyArray[@types.Instruction],
) -> Unit raise Error {
  let cache = self.cache
  let out = cache.out
  let id = self.ordinal
  let start = out.label()
  self.helper(ExceptionTryBegin, [Imm(id)])
  // Call setjmp in the generated frame itself. The second return sees
  // canonical operand homes and the locals as of the throw.
  if !out.arm {
    out.mov(7, 0)
  }
  out.imm(if out.arm { 1 } else { 6 }, 0L)
  out.call(
    External(ExternalSymbol(self.ctx.symbols.symbol_name(ExceptionSigsetjmp))),
  )
  out.test_zero(0)
  out.jump(start, cond=RawEq)
  let height = cache.stack.length()
  for h in handlers {
    let next = out.label()
    let depth = match h {
      Catch(tag, d) | CatchRef(tag, d) => {
        self.helper(ExceptionGetTag, [])
        out.imm(1, tag.to_int64())
        out.cmp(0, 1, wide=false)
        out.jump(next, cond=RawNe)
        let ft = self.ctx.module_.validated_func_type_at(self.ctx.tags[tag])
        let mut word = 0
        for ty in ft.params {
          for i in 0..<(if ty is V128 { 2 } else { 1 }) {
            self.helper(ExceptionGetValue, [Imm(word)])
            out.store(0, (cache.next() + i) * 8)
            word += 1
          }
          cache.push_home(value_kind(ty))
        }
        d
      }
      CatchAll(d) | CatchAllRef(d) => d
    }
    if h is CatchRef(_, _) || h is CatchAllRef(_) {
      self.helper(ExceptionGetRef, [])
      cache.root_result()
    }
    self.helper(ExceptionTryEnd, [Imm(id)])
    // Handler depths are relative to the enclosing block.
    self.branch(depth)
    cache.restore(height, [])
    out.bind(next)
  }
  self.helper(ExceptionDelegate, [Imm(1)])
  out.bind(start)
  let (params, results) = self.ctx.arity(t)
  self.enter(body[:], params, results, handler=id)
}
