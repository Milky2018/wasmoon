///|
priv struct WrapperClosureSite {
  first : Int32
  has_poll : Bool
  pre_first_gets : Set[Int32]
}

///|
priv struct ClosureBodyCost {
  cost : Int32
  may_suspend : Bool
}

///|
priv struct ClosureExpansionPlan {
  cost : Int32
  guard_subsequent : Bool
  inline_body_now : Bool
}

///|
/// A freshly constructed receiver cannot be mutated before the first call.
/// Under `--formbt`, entry polls are admitted and force a slot re-check on any
/// second call in the wrapper.
fn first_closure_call(
  wrapper : @milkir.Function,
  context : @wasm_milkir.WasmValidationContext,
  target : Int32,
  allow_polls~ : Bool = false,
) -> WrapperClosureSite? {
  guard wrapper.params is [(_, I64), (receiver, Ref), ..] &&
    !wrapper.blocks.is_empty() &&
    wrapper.blocks.length() <= 5 &&
    wrapper.blocks[0].params.is_empty() &&
    wrapper.results.length() == 1 else {
    return None
  }
  let cfg = @milkir.CFG::build(wrapper)
  let rpo = cfg.reverse_postorder()
  guard cfg.find_loops().is_empty() && rpo.length() == wrapper.blocks.length() else {
    return None
  }
  let blocks_by_id = Map::from_iter(wrapper.blocks.iter().map(b => (b.id, b)))
  let calls : Array[(Int32, Int32)] = []
  let mut has_poll = false
  for block_id in rpo {
    let block = blocks_by_id[block_id]
    match block.terminator {
      Some(Brnz(cond, _, _) | Brz(cond, _, _)) =>
        if cond == receiver {
          return None
        }
      Some(Jump(_, args)) => if args.contains(receiver) { return None }
      Some(Return(vals)) => if vals.contains(receiver) { return None }
      Some(Trap(_, _)) => ()
      _ => return None
    }
    for id in block.instruction_ids() {
      let inst = wrapper.instruction_by_id(id).unwrap()
      if inst.opcode is Scalar(_) {
        if inst.args.contains(receiver) {
          return None
        }
        continue
      }
      match @wasm_milkir.decode_opcode(inst.opcode) {
        Some(SafepointPoll) if allow_polls => has_poll = true
        Some(StructGet(_, 0)) if inst.args == [receiver] &&
          inst.results is [{ ty: CallableRef, .. }] => ()
        Some(CallRef(ty)) if context.function_has_type_index(target, ty) &&
          inst.args is [slot, self, .. rest] &&
          self == receiver &&
          !rest.contains(receiver) &&
          wrapper.defining_inst(slot) is Some(read) &&
          @wasm_milkir.decode_opcode(read.opcode) is Some(StructGet(_, 0)) =>
          calls.push((block.id, id))
        _ => return None
      }
    }
  }
  let first_site : (Int32, Int32)? = match calls {
    [(first_block, first)] => Some((first_block, first))
    [(a, first), (b, _)] if a == b || cfg.compute_dominance().dominates(a, b) =>
      Some((a, first))
    _ => None
  }
  guard first_site is Some((first_block_id, first_id)) else { return None }
  let after_first_blocks : Set[Int32] = Set([])
  let work = cfg.get_successors(first_block_id).copy()
  while !work.is_empty() {
    let next = work.pop().unwrap()
    if after_first_blocks.insert_and_check(next) {
      work.append(cfg.get_successors(next))
    }
  }
  let pre_first_gets : Set[Int32] = Set([])
  for block in wrapper.blocks {
    if block.id == first_block_id {
      for id in block.instruction_ids() {
        if id == first_id {
          break
        }
        if @wasm_milkir.decode_opcode(
            wrapper.instruction_by_id(id).unwrap().opcode,
          )
          is Some(StructGet(_, 0)) {
          pre_first_gets.insert(id)
        }
      }
    } else if !after_first_blocks.contains(block.id) {
      for id in block.instruction_ids() {
        if @wasm_milkir.decode_opcode(
            wrapper.instruction_by_id(id).unwrap().opcode,
          )
          is Some(StructGet(_, 0)) {
          pre_first_gets.insert(id)
        }
      }
    }
  }
  Some({ first: first_id, has_poll, pre_first_gets, })
}

///|
/// Admit small multi-block Wasm-GC closure bodies (such as those containing
/// `ref.as_non_null` traps, entry polls, or one nested trait `call_ref`) when
/// the closure receiver itself never escapes the body.
fn checked_closure_body_cost(body : @milkir.Function) -> ClosureBodyCost? {
  guard body.params is [(env, I64), (self_param, Ref), ..] &&
    body.results.length() == 1 &&
    !body.blocks.is_empty() &&
    body.blocks.length() <= 8 &&
    body.blocks[0].params.is_empty() else {
    return None
  }
  let cfg = @milkir.CFG::build(body)
  let rpo = cfg.reverse_postorder()
  guard cfg.find_loops().is_empty() && rpo.length() == body.blocks.length() else {
    return None
  }
  let blocks_by_id = Map::from_iter(body.blocks.iter().map(b => (b.id, b)))
  let self_aliases : Set[Int32] = Set([self_param.id])
  let mut cost = 0
  let mut calls = 0
  let mut may_suspend = false
  for block_id in rpo {
    let block = blocks_by_id[block_id]
    for id in block.instruction_ids() {
      let inst = body.instruction_by_id(id).unwrap()
      if inst.args.contains(env) {
        return None
      }
      let uses_self = inst.args.any(v => self_aliases.contains(v.id))
      match inst.opcode {
        Scalar(Copy) => {
          if uses_self && inst.results is [res] {
            self_aliases.insert(res.id)
          }
          cost += 1
        }
        Scalar(IntBinary(SignedDiv | UnsignedDiv | SignedRem | UnsignedRem)) => {
          if uses_self {
            return None
          }
          cost += 12
        }
        Scalar(_) => {
          if uses_self {
            return None
          }
          cost += 1
        }
        Ext(_, _) =>
          match @wasm_milkir.decode_opcode(inst.opcode) {
            Some(RefCast(_, _)) => {
              if uses_self && inst.results is [res] {
                self_aliases.insert(res.id)
              }
              cost += 3
            }
            Some(StructGet(_, _) | StructGetS(_, _, _) | StructGetU(_, _, _)) =>
              cost += 2
            Some(ArrayGet(_) | ArrayGetS(_, _) | ArrayGetU(_, _) | ArrayLen) => {
              if uses_self {
                return None
              }
              cost += 2
            }
            Some(SafepointPoll) => {
              may_suspend = true
              cost += 8
            }
            Some(CallRef(_)) => {
              if uses_self || calls >= 1 {
                return None
              }
              calls += 1
              may_suspend = true
              cost += 6
            }
            _ => return None
          }
        _ => return None
      }
      if cost > 48 {
        return None
      }
    }
    match block.terminator {
      Some(Return(results)) =>
        if results.length() != 1 ||
          results[0] == env ||
          self_aliases.contains(results[0].id) {
          return None
        }
      Some(Jump(_, args)) =>
        if args.any(v => self_aliases.contains(v.id)) {
          return None
        }
      Some(Branch(_, _, left_args, _, right_args)) =>
        if left_args.any(v => self_aliases.contains(v.id)) ||
          right_args.any(v => self_aliases.contains(v.id)) {
          return None
        }
      Some(Brnz(_, _, _) | Brz(_, _, _) | Trap(_, _)) => ()
      _ => return None
    }
  }
  Some({ cost: cost.max(1), may_suspend, })
}

///|
fn unwrap_value_copies(
  f : @milkir.Function,
  value : @milkir.Value,
) -> @milkir.Value {
  let mut cur = value
  for _ in 0..<8 {
    guard f.defining_inst(cur) is Some(inst) &&
      inst.opcode is Scalar(Copy) &&
      inst.args is [src] else {
      break
    }
    cur = src
  }
  cur
}

///|
fn unwrap_copy_def(f : @milkir.Function, v : @milkir.Value) -> @milkir.Inst? {
  f.defining_inst(unwrap_value_copies(f, v))
}

///|
/// Forward immutable Wasm-GC constructor fields, exact constructor casts, and
/// non-null constructor/funcref checks exposed after closure inlining.
fn fold_immutable_constructor_reads(
  f : @milkir.Function,
  context : @wasm_milkir.WasmValidationContext,
  fresh_box~ : @milkir.Inst? = None,
) -> Bool {
  let fresh_box_info : (Int32, Int32)? = match fresh_box {
    Some(box) =>
      match (@wasm_milkir.decode_opcode(box.opcode), box.results) {
        (Some(StructNew(box_ty)), [box_val]) => Some((box_val.id, box_ty))
        _ => None
      }
    None => None
  }
  let mut changed = false
  for block in f.blocks {
    for id in block.instruction_ids() {
      let inst = f.instruction_by_id(id).unwrap()
      if inst.opcode is Scalar(IntCompare(Eq | Ne)) &&
        inst.args is [lhs, rhs] &&
        lhs.ty is (Ref | CallableRef | OpaqueRef) {
        let non_null_side = if unwrap_copy_def(f, rhs)
          is Some({ opcode: Scalar(IntConst(0L)), .. }) {
          Some(lhs)
        } else if unwrap_copy_def(f, lhs)
          is Some({ opcode: Scalar(IntConst(0L)), .. }) {
          Some(rhs)
        } else {
          None
        }
        if non_null_side is Some(candidate) &&
          unwrap_copy_def(f, candidate) is Some(def) &&
          @wasm_milkir.decode_opcode(def.opcode)
          is Some(StructNew(_) | StructNewDefault(_) | GetFuncRef(_)) {
          let folded = if inst.opcode is Scalar(IntCompare(Eq)) {
            0L
          } else {
            1L
          }
          inst.set_opcode(Scalar(IntConst(folded)))
          inst.args.clear()
          changed = true
          continue
        }
      }
      match @wasm_milkir.decode_opcode(inst.opcode) {
        Some(RefCast(target_ty, _)) if inst.args is [arg] &&
          unwrap_copy_def(f, arg) is Some(ctor) &&
          @wasm_milkir.decode_opcode(ctor.opcode)
          is Some(StructNew(actual_ty) | StructNewDefault(actual_ty)) &&
          target_ty == actual_ty => {
          inst.set_opcode(Scalar(Copy))
          inst.args[0] = ctor.results[0]
          changed = true
        }
        Some(StructGet(get_ty, field)) if inst.args is [arg] &&
          inst.results is [res] &&
          unwrap_copy_def(f, arg) is Some(ctor) &&
          @wasm_milkir.decode_opcode(ctor.opcode) is Some(StructNew(actual_ty)) &&
          ctor.args.get(field) is Some(initial) &&
          initial.ty == res.ty => {
          let is_fresh_box = fresh_box_info ==
            Some((ctor.results[0].id, actual_ty)) &&
            get_ty == actual_ty
          let is_immutable = context.struct_field(actual_ty, field)
            is Some(c_act) &&
            !c_act.mutable_ &&
            context.struct_field(get_ty, field) is Some(c_get) &&
            !c_get.mutable_ &&
            c_act.storage == c_get.storage
          if is_fresh_box || is_immutable {
            inst.set_opcode(Scalar(Copy))
            inst.args[0] = initial
            changed = true
          }
        }
        _ => ()
      }
    }
  }
  changed
}

///|
priv struct ClosurePlan {
  reference : @milkir.Value
  target : Int32
  first : Int32
  guard_subsequent : Bool
  sole_box_use : Bool
  pre_first_gets : Set[Int32]
  sites : Set[Int32]
}

///|
fn rewrite_call_ref_to_direct(
  inst : @milkir.Inst,
  target : Int32,
  sites : Set[Int32],
) -> Unit {
  sites.insert(inst.id)
  let args = inst.args[1:].to_owned()
  inst.args.clear()
  inst.args.append(args)
  inst.set_opcode(
    Ext(
      @wasm_milkir.encode(WasmCall(target)),
      Signature(inst.args.map(v => v.ty), inst.results.map(v => v.ty)),
    ),
  )
}

///|
fn emit_closure_target_guard(
  f : @milkir.Function,
  block : @milkir.Block,
  inst : @milkir.Inst,
  reference : @milkir.Value,
  target : Int32,
) -> (@milkir.Block, @milkir.Block) {
  let condition = f.new_value(I32)
  let check = f.new_inst(
    Ext(
      @wasm_milkir.encode(ExecutableFuncRefEq(target)),
      Signature([CallableRef, CallableRef], [I32]),
    ),
    [inst.args[0], reference],
    [condition],
  )
  for item in inst.metadata {
    check.add_metadata(item)
  }
  block.append_inst(check)
  let hit = f.new_block0()
  let miss = f.new_block0()
  block.set_terminator(
    Branch(condition, hit.id, [], miss.id, []),
    metadata=inst.metadata.copy(),
  )
  (hit, miss)
}

///|
/// Check at the first call, after any preceding traps. On a miss, replay
/// the read-only prefix in the original wrapper so subsequent slot reads
/// observe any mutations made by the replacement.
fn resolve_closure_instruction(
  f : @milkir.Function,
  block : @milkir.Block,
  inst : @milkir.Inst,
  plan : ClosurePlan,
  source_id~ : Int32,
  first~ : Bool,
  wrapper : @milkir.Inst,
  continuation : @milkir.Block,
) -> @milkir.Block {
  let {
    reference,
    target,
    guard_subsequent,
    sole_box_use,
    pre_first_gets,
    sites,
    ..
  } = plan
  let mut current = block
  match @wasm_milkir.decode_opcode(inst.opcode) {
    Some(StructGet(_, 0)) =>
      if pre_first_gets.contains(source_id) || !guard_subsequent || sole_box_use {
        inst.set_opcode(Scalar(Copy))
        inst.args[0] = reference
      }
    Some(CallRef(_)) =>
      if first {
        let (hit, miss) = emit_closure_target_guard(
          f, block, inst, reference, target,
        )
        let result = f.new_value(wrapper.results[0].ty)
        let original = f.new_inst(wrapper.opcode, wrapper.args.copy(), [result])
        for item in wrapper.metadata {
          original.add_metadata(item)
        }
        miss.append_inst(original)
        miss.set_terminator(Jump(continuation.id, [result]))
        current = hit
        rewrite_call_ref_to_direct(inst, target, sites)
      } else if guard_subsequent {
        let (hit, miss) = emit_closure_target_guard(
          f, block, inst, reference, target,
        )
        let join = f.new_block0()
        let res_ty = inst.results[0].ty
        let joined = f.append_block_param(join, res_ty)
        let fast_args = inst.args[1:].to_owned()
        let fast_res = f.new_value(res_ty)
        let direct = f.new_inst(
          Ext(
            @wasm_milkir.encode(WasmCall(target)),
            Signature(fast_args.map(v => v.ty), [res_ty]),
          ),
          fast_args,
          [fast_res],
        )
        for item in inst.metadata {
          direct.add_metadata(item)
        }
        sites.insert(direct.id)
        hit.append_inst(direct)
        hit.set_terminator(Jump(join.id, [fast_res]))
        let slow_res = f.new_value(res_ty)
        let indirect = f.new_inst(inst.opcode, inst.args.copy(), [slow_res])
        for item in inst.metadata {
          indirect.add_metadata(item)
        }
        miss.append_inst(indirect)
        miss.set_terminator(Jump(join.id, [slow_res]))
        inst.set_opcode(Scalar(Copy))
        inst.args.clear()
        inst.args.push(joined)
        current = join
      } else {
        rewrite_call_ref_to_direct(inst, target, sites)
      }
    _ => ()
  }
  current
}

///|
fn inline_fresh_closures(
  f : @milkir.Function,
  callees : Map[Int32, @milkir.Function],
  context : @wasm_milkir.WasmValidationContext,
  templates : Map[Int32, ScalarLeaf],
  sites : Set[Int32],
  expand_checked_leaves : Bool,
  verify_ir : Bool,
) -> Bool raise @milkir.VerifyError {
  let mut expanded = 0
  let mut inlined_multi_body = false
  let reachable : Set[Int32] = Set::from_iter(
    @milkir.CFG::build(f).reverse_postorder().iter(),
  )
  for block in f.blocks.copy() {
    if !reachable.contains(block.id) {
      continue
    }
    if expanded == 4 {
      break
    }
    let ids = block.instruction_ids()
    for pos, id in ids {
      let call = f.instruction_by_id(id).unwrap()
      guard pos > 0 &&
        call.args is [receiver, ..] &&
        receiver.ty == Ref &&
        @wasm_milkir.decode_opcode(call.opcode) is Some(WasmCall(index)) &&
        f.defining_inst(receiver) is Some(box) &&
        ids[0:pos].contains(box.id) &&
        ({
          let mut after_box = false
          let mut safe_between = true
          for prev_id in ids[0:pos] {
            if prev_id == box.id {
              after_box = true
              continue
            }
            if after_box {
              let between = f.instruction_by_id(prev_id).unwrap()
              if !(between.opcode is Scalar(_)) &&
                !(@wasm_milkir.decode_opcode(between.opcode)
                is Some(GetFuncRef(_))) {
                safe_between = false
                break
              }
            }
          }
          after_box && safe_between
        }) &&
        @wasm_milkir.decode_opcode(box.opcode) is Some(StructNew(_)) &&
        box.args is [reference, ..] &&
        reference.ty == CallableRef &&
        f.defining_inst(reference) is Some(def) &&
        @wasm_milkir.decode_opcode(def.opcode) is Some(GetFuncRef(target)) &&
        callees.get(index) is Some(wrapper) &&
        context.admits_function_body(index, wrapper) &&
        first_closure_call(
          wrapper,
          context,
          target,
          allow_polls=expand_checked_leaves,
        )
        is Some({ first, has_poll: wrapper_has_poll, pre_first_gets, }) &&
        callees.get(target) is Some(body) &&
        context.admits_function_body(target, body) else {
        continue
      }
      let leaf_cost = if !wrapper_has_poll {
        reference_leaf_cost(
          body,
          polling=false,
          allow_packed=expand_checked_leaves,
        )
      } else {
        None
      }
      let multi_plan : ClosureExpansionPlan? = match leaf_cost {
        Some(cost) =>
          Some({ cost, guard_subsequent: false, inline_body_now: false, })
        None if expand_checked_leaves =>
          match checked_closure_body_cost(body) {
            Some({ cost, may_suspend: body_may_suspend, }) =>
              Some({
                cost,
                guard_subsequent: wrapper_has_poll || body_may_suspend,
                inline_body_now: true,
              })
            None => None
          }
        None => None
      }
      guard multi_plan is Some({ cost, guard_subsequent, inline_body_now, }) else {
        continue
      }
      let uses = @generic.compute_use_counts(f)
      let sole_box_use = uses.get(receiver.id).unwrap_or(0) == 1
      if verify_ir {
        @wasm_milkir.verify_function_with_context(wrapper, context)
        @wasm_milkir.verify_function_with_context(body, context)
      }
      if inline_body_now {
        let direct_sites : Set[Int32] = Set([])
        inline_result_call(
          f,
          block,
          call,
          wrapper,
          index,
          Closure({
            reference,
            target,
            first,
            guard_subsequent,
            sole_box_use,
            pre_first_gets,
            sites: direct_sites,
          }),
        )
        for site_id in direct_sites {
          for candidate_block in f.blocks.copy() {
            if candidate_block.instruction_ids().contains(site_id) {
              inline_result_call(
                f,
                candidate_block,
                f.instruction_by_id(site_id).unwrap(),
                body,
                target,
                Direct,
              )
              break
            }
          }
        }
        fold_immutable_constructor_reads(
          f,
          context,
          fresh_box=if sole_box_use { Some(box) } else { None },
        )
        |> ignore
        inlined_multi_body = true
      } else {
        templates[target] = {
          body,
          cost,
          kind: ScalarLeafBody,
          traps_or_polls: false,
          nested: [],
        }
        inline_result_call(
          f,
          block,
          call,
          wrapper,
          index,
          Closure({
            reference,
            target,
            first,
            guard_subsequent,
            sole_box_use,
            pre_first_gets,
            sites,
          }),
        )
      }
      expanded += 1
      break
    }
  }
  if inlined_multi_body {
    @generic.simplify_cfg(f) |> ignore
    if expand_checked_leaves {
      eliminate_dead_formbt_values(f) |> ignore
    }
  }
  expanded > 0
}
