///|
pub struct Context {
  module_ : @types.Module
  signatures : Array[@native.Signature]
  abi : @abi.InternalAbi
  arm : Bool
  imports : Int32
  poll : @native.ExternalSymbol?
  memory32 : Int32?
  globals : Array[@types.ValueType]
  globals_offset : Int32
  table64 : Array[Bool]
  symbols : @runtime.RuntimeSymbols
  signature : (@types.FuncType) -> @native.Signature
  canonical : Bool
}

///|
pub fn Context::new(
  module_ : @types.Module,
  signatures : Array[@native.Signature],
  abi : @abi.InternalAbi,
  arm~ : Bool,
  imports~ : Int32,
  poll~ : @native.ExternalSymbol?,
  memory32~ : Int32?,
  globals_offset~ : Int32,
  symbols~ : @runtime.RuntimeSymbols,
  signature~ : (@types.FuncType) -> @native.Signature,
  canonical~ : Bool,
) -> Context {
  let globals = []
  let table64 = []
  for imp in module_.imports {
    match imp.desc {
      Global(g) => globals.push(g.value_type)
      Table(t) => table64.push(t.is_table64)
      _ => ()
    }
  }
  for g in module_.globals {
    globals.push(g.type_.value_type)
  }
  for t in module_.tables {
    table64.push(t.type_.is_table64)
  }
  {
    module_,
    signatures,
    abi,
    arm,
    imports,
    poll,
    memory32,
    globals,
    globals_offset,
    table64,
    symbols,
    signature,
    canonical,
  }
}

///|
fn Context::plan(
  self : Context,
  index : Int32,
) -> @abi.InternalCallPlan raise Error {
  self.call_layout(self.signatures[index])
}

///|
fn Context::call_layout(
  self : Context,
  sig : @native.Signature,
) -> @abi.InternalCallPlan raise Error {
  for ty in sig.params {
    guard ty is I32 || ty is I64 || ty is F32 || ty is F64 else {
      raise CompileError("unsupported parameter type")
    }
  }
  for ty in sig.results {
    guard ty is I32 || ty is I64 || ty is F32 || ty is F64 else {
      raise CompileError("unsupported result type")
    }
  }
  let plan = self.abi.call_plan(Signature([Ptr64, ..sig.params], sig.results))
  guard plan.stack_size + plan.result_area_size <= 32752 else {
    raise CompileError("stack argument area too large")
  }
  plan
}

///|
fn CacheState::enter(self : CacheState, plan : @abi.InternalCallPlan) -> Unit {
  let out = self.out
  for i, arg in plan.arguments {
    match arg {
      CallRegister(r) =>
        if r.class is Int {
          out.store(r.id, i * 8)
        } else {
          out.fp_slot(r.id, i * 8, true)
        }
      CallStack(offset) => {
        out.load(11, out.fp, 16 + offset)
        out.store(11, i * 8)
      }
    }
  }
  if self.base > plan.arguments.length() {
    out.imm(0, 0L)
    for i in plan.arguments.length()..<self.base {
      out.store(0, i * 8)
    }
  }
  if plan.result_area_register() is Some(r) {
    out.store(r.id, (self.base - 1) * 8)
  }
}

///|
fn CacheState::invoke(
  self : CacheState,
  index : Int32?,
  plan : @abi.InternalCallPlan,
  tail~ : Int32? = None,
) -> Unit raise Error {
  let out = self.out
  let first = self.stack.length() + 1 - plan.arguments.length()
  // A nested call's hidden result pointer overwrites callee-saved R12 on
  // x64. Keep its original value above the results, preserving alignment.
  let save_r12 = !out.arm && tail is None && plan.result_area_size > 0
  let area = if tail is Some(_) {
    0
  } else {
    plan.result_area_size + (if save_r12 { 16 } else { 0 })
  }
  let total = plan.stack_size + area
  guard (self.base + self.stack.length()) * 8 + total <= 32768 &&
    (self.base + first + plan.results.length()) * 8 + area <= 32768 else {
    raise CompileError("outgoing frame too large")
  }
  self.sync()
  // Probe large outgoing areas just like the entry frame.
  for left = total; left > 0; left = left - 4096 {
    out.adjust(left.min(4096), true)
    if left >= 4096 {
      out.store(11, 0)
    }
  }
  for i, arg in plan.arguments {
    let src = total + (if i == 0 { 0 } else { 8 * (self.base + first + i - 1) })
    match arg {
      CallRegister(r) =>
        if r.class is Int {
          out.load(r.id, out.sp, src)
        } else {
          out.fp_slot(r.id, src, false)
        }
      CallStack(offset) => {
        out.load(11, out.sp, src)
        out.store(11, offset)
      }
    }
  }
  if plan.result_area_register() is Some(r) {
    if tail is Some(_) {
      out.load(r.id, out.sp, total + (self.base - 1) * 8)
    } else if out.arm {
      out.a.emit_word(
        0x910003e8U | ((plan.stack_size % 4096).reinterpret_as_uint() << 10),
      )
      if plan.stack_size >= 4096 {
        out.a.emit_word(
          0x91400108U | ((plan.stack_size / 4096).reinterpret_as_uint() << 10),
        )
      }
    } else {
      out.store(r.id, plan.stack_size + plan.result_area_size)
      out.x.x86_emit_lea_disp(R64, r.id, 4, plan.stack_size)
    }
  }
  // Reuse the indirect-call register for a target that can still tier up.
  let direct = if index is Some(i) &&
    out.mutable_callee is Some(is_mutable) &&
    is_mutable(i) {
    let target = if out.arm { 16 } else { 0 }
    out.load_table(target, if out.arm { 0 } else { 7 }, NovaTargets)
    if out.arm && i >= 4096 {
      out.imm(11, i.to_int64() * 8L)
      out.binary(Add, true, dst=target, src=11)
      out.load(target, target, 0)
    } else {
      out.load(target, target, i * 8)
    }
    None
  } else {
    index
  }
  if tail is Some(incoming) {
    out.tail_call(direct, incoming, plan.stack_size)
    return
  }
  if direct is Some(i) {
    out.call(Code(CodeSymbol("wasm.func.\{i}")))
  } else if out.arm {
    out.a.emit_word(@a64.encode_register_branch(16, link=true))
  } else {
    out.x.x86_emit_call_r64(0)
  }
  if save_r12 {
    out.load(12, out.sp, plan.result_area_size)
  }
  for i, res in plan.results {
    if res is CallResultRegister(r) {
      let dest = area + (self.base + first + i) * 8
      if r.class is Int {
        out.store(r.id, dest)
      } else {
        out.fp_slot(r.id, dest, true)
      }
    } else if res is CallResultArea(offset, _) {
      out.load(11, out.sp, offset)
      out.store(11, area + (self.base + first + i) * 8)
    }
  }
  out.adjust(area, false)
  self.restore(first + plan.results.length())
}

///|
fn CacheState::leave(self : CacheState, plan : @abi.InternalCallPlan) -> Unit {
  if plan.result_area_size > 0 {
    self.out.load(11, self.out.sp, (self.base - 1) * 8)
    for i, res in plan.results {
      if res is CallResultArea(offset, _) {
        self.out.load(0, self.out.sp, (self.base + i) * 8)
        if self.out.arm {
          self.out.arm_mem(0xf9000000U, 0, 11, offset / 8)
        } else {
          self.out.x.x86_emit_mov_m64_r64(11, offset, 0)
        }
      }
    }
  }
  for i, res in plan.results {
    if res is CallResultRegister(r) {
      let src = (self.base + i) * 8
      if r.class is Int {
        self.out.load(r.id, self.out.sp, src)
      } else {
        self.out.fp_slot(r.id, src, false)
      }
    }
  }
  self.out.ret(plan.stack_size)
}

///|
priv enum HelperArg {
  Word
  Wide
  Imm(Int32)
}

///|
/// Runtime helpers take VMContext followed by at most five integer arguments.
/// Spill before assigning the guest helper ABI registers in reverse order.
fn Compiler::helper(
  self : Compiler,
  helper : @runtime.WasmRuntimeHelper,
  args : Array[HelperArg],
) -> Unit {
  let out = self.cache.out
  self.cache.sync()
  let regs = if out.arm { [0, 1, 2, 3, 4, 5] } else { [7, 6, 2, 1, 8, 9] }
  for i = args.length() - 1; i >= 0; i = i - 1 {
    let dst = regs[i + 1]
    match args[i] {
      Imm(n) => out.imm(dst, n.to_int64())
      Word => {
        self.cache.take(dst)
        out.mov(dst, dst, wide=false)
      }
      Wide => self.cache.take(dst)
    }
  }
  out.load(regs[0], out.sp, 0)
  out.call(External(ExternalSymbol(self.ctx.symbols.symbol_name(helper))))
}

///|
fn Asm::fp_slot(self : Asm, reg : Int32, offset : Int32, store : Bool) -> Unit {
  if self.arm {
    self.arm_mem(
      if store {
        0xfd000000U
      } else {
        0xfd400000U
      },
      reg,
      31,
      offset / 8,
    )
  } else if store {
    self.x.x86_emit_movsd_m64_xmm(4, offset, reg)
  } else {
    self.x.x86_emit_movsd_xmm_m64(reg, 4, offset)
  }
}
