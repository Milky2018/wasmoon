///|
priv struct OsrExit {
  label : Int32
  mask : Int32
  ordinal : Int32
  plan : @abi.InternalCallPlan
  sig : @native.Signature
  homes : Array[Int32]
}

///|
/// Allocation stack maps are keyed by the original function index. Do not
/// emit another allocating body under that identity.
fn supports_osr(code : @types.FunctionCode) -> Bool {
  let pending = [code.body]
  while pending.pop() is Some(body) {
    for op in body {
      match op {
        Block(_, nested) | Loop(_, nested) => pending.push(nested)
        If(_, yes, no) => {
          pending.push(yes)
          pending.push(no)
        }
        TryTable(_, _, _)
        | StructNew(_)
        | StructNewDefault(_)
        | ArrayNew(_)
        | ArrayNewDefault(_)
        | ArrayNewFixed(_, _)
        | ArrayNewData(_, _)
        | ArrayNewElem(_, _) => return false
        _ => ()
      }
    }
  }
  true
}

///|
fn Compiler::osr_label(
  self : Compiler,
  depth : Int32,
  dest : Control,
  mask : Int32,
) -> Int32? raise Error {
  guard self.budget is Some(_) && self.osr is Some(points) else { return None }
  if dest.osr_label is Some(_) {
    return dest.osr_label
  }
  let module_ = self.ctx.module_
  let body_index = self.index - self.ctx.imports
  let code = module_.codes[body_index]
  if self.osr_safe is None {
    self.osr_safe = Some(supports_osr(code))
  }
  guard self.osr_safe is Some(true) else { return None }
  let ft = module_.validated_func_type_at(module_.funcs[body_index])
  let params = ft.params[:].to_owned()
  params.append(code.locals[:])
  // Scalar stack slots hold raw bits. The frontend knows the exact types
  // when it reaches this loop in the original validated function.
  for i in 0..<dest.base {
    match self.cache.stack[i] {
      Root(_) => return None
      Vector(_) => params.push(V128)
      _ => params.push(I64)
    }
  }
  let parent = self.frames[self.frames.length() - 2 - depth]
  guard parent.body[parent.cursor - 1] is Loop(ty, _) else { return None }
  match ty {
    InlineType(ts, _) => params.append(ts[:])
    TypeIndex(i) => params.append(module_.validated_func_type_at(i).params[:])
    _ => ()
  }
  guard params.iter().all(t => t is (I32 | I64 | F32 | F64 | V128)) else {
    return None
  }
  let signature = @types.FuncType(params, ft.results)
  let sig = (self.ctx.signature)(signature)
  let plan = self.ctx.abi.call_plan(
    Signature([Ptr64, ..sig.params], sig.results),
  )
  // The loop arguments have already been transferred to their header homes.
  let homes = self.cache.locals.map(loc => loc.slot())
  homes.append(self.cache.homes[:dest.base])
  let mut slot = self.cache.homes[dest.base]
  for ty in dest.params {
    homes.push(slot)
    slot += if ty is V128 { 2 } else { 1 }
  }
  if slot * 8 + plan.stack_size > 32768 ||
    plan.stack_size + plan.result_area_size > 32752 {
    return None
  }
  let label = self.cache.out.label()
  points[(self.index, dest.ordinal)] = signature
  self.slow_paths.push({ label, mask, ordinal: dest.ordinal, plan, sig, homes, })
  dest.osr_label = Some(label)
  Some(label)
}

///|
/// All incoming edges have already merged into the header's register mask.
/// Spill those registers only on the cold edge, before entering the bridge.
fn Compiler::emit_osr(self : Compiler, exit : OsrExit) -> Unit {
  let cache = self.cache
  let out = cache.out
  out.bind(exit.label)
  cache.dirty = exit.mask
  cache.merge_locals(0)
  out.load(if out.arm { 0 } else { 7 }, out.sp, 0)
  out.imm(if out.arm { 1 } else { 6 }, self.index.to_int64())
  out.imm(2, exit.ordinal.to_int64())
  out.call(External(ExternalSymbol("nova.bridge")))
  if out.arm {
    out.mov(16, 0)
  }
  cache.pass_arguments(
    exit.plan,
    exit.sig,
    exit.plan.stack_size,
    exit.homes[1:],
    tail=true,
  )
  out.tail_call(None, self.incoming, exit.plan.stack_size)
}
