// IR Optimization Passes
// Implements target-independent optimizations on the high-level IR

///|
/// Result of an optimization pass
#derive(Eq)
pub struct OptResult {
  mut changed : Bool // Whether the IR was modified
}

///|
fn OptResult::OptResult() -> OptResult {
  { changed: false, }
}

///|
/// Mark that the IR was changed
fn OptResult::mark_changed(self : OptResult) -> Unit {
  self.changed = true
}

// ============ Dead Code Elimination ============

///|
/// Dead Code Elimination (DCE)
/// Removes instructions whose results are never used
fn eliminate_dead_code(func : @milkir.Function) -> OptResult {
  let result = OptResult()
  let use_counts = compute_use_counts(func)
  let dead_insts = FixedArray::make(func.next_inst_id, false)
  let worklist : Array[@milkir.Inst] = []
  for block in func.blocks {
    for inst_id in block.instruction_ids() {
      let inst = func.instruction_at(inst_id)
      match inst.results {
        [] => continue
        [value] => if use_counts[value.id] != 0 { continue }
        results => if results.any(v => use_counts[v.id] != 0) { continue }
      }
      if !opcode_semantics(inst.opcode).must_preserve_if_unused() {
        dead_insts[inst.id] = true
        worklist.push(inst)
        result.mark_changed()
      }
    }
  }
  while worklist.pop() is Some(inst) {
    for operand in inst.operands {
      let count = use_counts[operand.id]
      if count > 0 {
        let remaining = count - 1
        use_counts[operand.id] = remaining
        if remaining == 0 && func.defining_inst(operand) is Some(definition) {
          if !dead_insts[definition.id] &&
            definition.results.all(value => use_counts[value.id] == 0) &&
            !opcode_semantics(definition.opcode).must_preserve_if_unused() {
            dead_insts[definition.id] = true
            worklist.push(definition)
            result.mark_changed()
          }
        }
      }
    }
  }
  if result.changed {
    let keep = (inst_id : Int32) => !dead_insts[inst_id]
    for block in func.blocks {
      block.retain_instruction_ids(keep)
    }
  }
  result
}

// ============ Constant Folding ============

///|
/// Constant Folding
/// Evaluates constant expressions at compile time
fn fold_constants(func : @milkir.Function, has_copy : Ref[Bool]) -> OptResult {
  let result = OptResult()
  // Map from value id to constant value (if known)
  let constants : Array[ConstValue?] = Array::make(func.next_value_id, None)
  for block in func.blocks {
    for inst_id in block.instruction_ids() {
      let inst = func.instruction_at(inst_id)
      // First, record any constant instruction
      match inst.opcode {
        Scalar(Copy) => has_copy.val = true
        Scalar(IntConst(v)) =>
          match inst.first_result() {
            Some(r) =>
              if r.ty is I32 {
                constants[r.id] = Some(I32(v.to_int()))
              } else {
                constants[r.id] = Some(I64(v))
              }
            None => ()
          }
        Scalar(FloatConst32(bits)) =>
          match inst.first_result() {
            Some(r) =>
              constants[r.id] = Some(F32(Float::reinterpret_from_uint(bits)))
            None => ()
          }
        Scalar(FloatConst64(bits)) =>
          match inst.first_result() {
            Some(r) => constants[r.id] = Some(F64(bits.reinterpret_as_double()))
            None => ()
          }
        _ => ()
      }
      // Then try to fold the instruction
      if try_fold_constant(inst, constants) is Some(const_val) &&
        inst.first_result() is Some(v) {
        constants[v.id] = Some(const_val)
        // Replace instruction with constant
        inst.set_opcode(const_val.to_opcode())
        // Clear operands since this is now a constant
        inst.operands.clear()
        result.mark_changed()
      }
    }
  }
  result
}

///|
/// Constant value representation
priv enum ConstValue {
  I32(Int32)
  I64(Int64)
  F32(Float)
  F64(Double)
}

///|
/// Convert constant value to opcode
fn ConstValue::to_opcode(self : ConstValue) -> @milkir.Opcode {
  match self {
    I32(v) => Scalar(IntConst(v.to_int64()))
    I64(v) => Scalar(IntConst(v))
    F32(v) => Scalar(FloatConst32(v.reinterpret_as_uint()))
    F64(v) => Scalar(FloatConst64(v.reinterpret_as_uint64()))
  }
}

///|
/// Try to fold an instruction to a constant
fn try_fold_constant(
  inst : @milkir.Inst,
  constants : Array[ConstValue?],
) -> ConstValue? {
  match inst.opcode {
    // Constants are already folded
    Scalar(IntConst(_)) | Scalar(FloatConst32(_)) | Scalar(FloatConst64(_)) =>
      None
    // Binary integer operations
    Scalar(IntBinary(Add)) =>
      fold_binary_int(inst, constants, fn(a, b) { a + b })
    Scalar(IntBinary(Sub)) =>
      fold_binary_int(inst, constants, fn(a, b) { a - b })
    Scalar(IntBinary(Mul)) =>
      fold_binary_int(inst, constants, fn(a, b) { a * b })
    Scalar(IntBinary(SignedDiv)) => fold_sdiv(inst, constants)
    Scalar(IntBinary(UnsignedDiv)) => fold_udiv(inst, constants)
    // Bitwise operations
    Scalar(IntBinary(And)) =>
      fold_binary_int(inst, constants, fn(a, b) { a & b })
    Scalar(IntBinary(Or)) =>
      fold_binary_int(inst, constants, fn(a, b) { a | b })
    Scalar(IntBinary(Xor)) =>
      fold_binary_int(inst, constants, fn(a, b) { a ^ b })
    Scalar(IntBinary(ShiftLeft)) => fold_ishl(inst, constants)
    Scalar(IntBinary(SignedShiftRight)) => fold_sshr(inst, constants)
    Scalar(IntBinary(UnsignedShiftRight)) => fold_ushr(inst, constants)
    Scalar(IntBinary(SignedRem)) => fold_srem(inst, constants)
    Scalar(IntBinary(UnsignedRem)) => fold_urem(inst, constants)
    // Float operations
    Scalar(FloatBinary(op)) if op is (Add | Sub | Mul | Div) =>
      fold_binary_float(inst, constants, op)
    // Comparisons
    Scalar(IntCompare(cc)) => fold_icmp(inst, constants, cc)
    _ => None
  }
}

///|
/// Get constant value for a value
#inline
fn get_const(v : @milkir.Value, constants : Array[ConstValue?]) -> ConstValue? {
  constants[v.id]
}

///|
/// Fold binary integer operation
fn fold_binary_int(
  inst : @milkir.Inst,
  constants : Array[ConstValue?],
  op : (Int64, Int64) -> Int64,
) -> ConstValue? {
  if inst.operands.length() != 2 {
    return None
  }
  let a = get_const(inst.operands[0], constants)
  let b = get_const(inst.operands[1], constants)
  match (a, b) {
    (Some(I32(va)), Some(I32(vb))) =>
      Some(I32(op(va.to_int64(), vb.to_int64()).to_int()))
    (Some(I64(va)), Some(I64(vb))) => Some(I64(op(va, vb)))
    _ => None
  }
}

///|
/// Fold binary float operation
fn fold_binary_float(
  inst : @milkir.Inst,
  constants : Array[ConstValue?],
  op : @milkir.FloatBinaryOp,
) -> ConstValue? {
  if inst.operands.length() != 2 {
    return None
  }
  let a = get_const(inst.operands[0], constants)
  let b = get_const(inst.operands[1], constants)
  match (a, b) {
    (Some(F32(va)), Some(F32(vb))) => {
      let value = match op {
        Add => va + vb
        Sub => va - vb
        Mul => va * vb
        Div => va / vb
        _ => return None
      }
      if value.is_nan() {
        None
      } else {
        Some(F32(value))
      }
    }
    (Some(F64(va)), Some(F64(vb))) => {
      let value = match op {
        Add => va + vb
        Sub => va - vb
        Mul => va * vb
        Div => va / vb
        _ => return None
      }
      if value.is_nan() {
        None
      } else {
        Some(F64(value))
      }
    }
    _ => None
  }
}

///|
/// Fold integer comparison
fn fold_icmp(
  inst : @milkir.Inst,
  constants : Array[ConstValue?],
  cc : @milkir.IntCC,
) -> ConstValue? {
  if inst.operands.length() != 2 {
    return None
  }
  let a = get_const(inst.operands[0], constants)
  let b = get_const(inst.operands[1], constants)
  match (a, b) {
    (Some(I32(va)), Some(I32(vb))) => {
      let result = eval_icmp_i32(cc, va, vb)
      Some(I32(if result { 1 } else { 0 }))
    }
    (Some(I64(va)), Some(I64(vb))) => {
      let result = eval_icmp_i64(cc, va, vb)
      Some(I32(if result { 1 } else { 0 }))
    }
    _ => None
  }
}

///|
fn fold_ishl(
  inst : @milkir.Inst,
  constants : Array[ConstValue?],
) -> ConstValue? {
  if inst.operands.length() != 2 {
    return None
  }
  match
    (
      get_const(inst.operands[0], constants),
      get_const(inst.operands[1], constants),
    ) {
    (Some(I32(a)), Some(I32(b))) => Some(I32(a << (b % 32)))
    (Some(I64(a)), Some(I64(b))) => Some(I64(a << (b.to_int() % 64)))
    _ => None
  }
}

///|
fn fold_sshr(
  inst : @milkir.Inst,
  constants : Array[ConstValue?],
) -> ConstValue? {
  if inst.operands.length() != 2 {
    return None
  }
  match
    (
      get_const(inst.operands[0], constants),
      get_const(inst.operands[1], constants),
    ) {
    (Some(I32(a)), Some(I32(b))) => Some(I32(a >> (b % 32)))
    (Some(I64(a)), Some(I64(b))) => Some(I64(a >> (b.to_int() % 64)))
    _ => None
  }
}

///|
fn fold_ushr(
  inst : @milkir.Inst,
  constants : Array[ConstValue?],
) -> ConstValue? {
  if inst.operands.length() != 2 {
    return None
  }
  match
    (
      get_const(inst.operands[0], constants),
      get_const(inst.operands[1], constants),
    ) {
    (Some(I32(a)), Some(I32(b))) => {
      let shift = b % 32
      let result = (a.reinterpret_as_uint() >> shift)
        |> UInt32::reinterpret_as_int
      Some(I32(result))
    }
    (Some(I64(a)), Some(I64(b))) => {
      let shift = b.to_int() % 64
      let result = (a.reinterpret_as_uint64() >> shift).reinterpret_as_int64()
      Some(I64(result))
    }
    _ => None
  }
}

///|
fn fold_sdiv(
  inst : @milkir.Inst,
  constants : Array[ConstValue?],
) -> ConstValue? {
  if inst.operands.length() != 2 {
    return None
  }
  match
    (
      get_const(inst.operands[0], constants),
      get_const(inst.operands[1], constants),
    ) {
    (Some(I32(a)), Some(I32(b))) =>
      if b == 0 {
        None
      } else if a == -2147483648 && b == -1 {
        None
      } else {
        Some(I32(a / b))
      }
    (Some(I64(a)), Some(I64(b))) =>
      if b == 0L {
        None
      } else if a == -9223372036854775808L && b == -1L {
        None
      } else {
        Some(I64(a / b))
      }
    _ => None
  }
}

///|
fn fold_udiv(
  inst : @milkir.Inst,
  constants : Array[ConstValue?],
) -> ConstValue? {
  if inst.operands.length() != 2 {
    return None
  }
  match
    (
      get_const(inst.operands[0], constants),
      get_const(inst.operands[1], constants),
    ) {
    (Some(I32(a)), Some(I32(b))) =>
      if b == 0 {
        None
      } else {
        let result = (a.reinterpret_as_uint() / b.reinterpret_as_uint())
          |> UInt32::reinterpret_as_int
        Some(I32(result))
      }
    (Some(I64(a)), Some(I64(b))) =>
      if b == 0L {
        None
      } else {
        let result = (a.reinterpret_as_uint64() / b.reinterpret_as_uint64())
          |> UInt64::reinterpret_as_int64
        Some(I64(result))
      }
    _ => None
  }
}

///|
fn fold_srem(
  inst : @milkir.Inst,
  constants : Array[ConstValue?],
) -> ConstValue? {
  if inst.operands.length() != 2 {
    return None
  }
  match
    (
      get_const(inst.operands[0], constants),
      get_const(inst.operands[1], constants),
    ) {
    // MIN % -1 is zero in Wasm, but the host division can overflow.
    (Some(I32(_)), Some(I32(-1))) => Some(I32(0))
    (Some(I64(_)), Some(I64(-1L))) => Some(I64(0L))
    (Some(I32(a)), Some(I32(b))) => if b == 0 { None } else { Some(I32(a % b)) }
    (Some(I64(a)), Some(I64(b))) =>
      if b == 0L {
        None
      } else {
        Some(I64(a % b))
      }
    _ => None
  }
}

///|
fn fold_urem(
  inst : @milkir.Inst,
  constants : Array[ConstValue?],
) -> ConstValue? {
  if inst.operands.length() != 2 {
    return None
  }
  match
    (
      get_const(inst.operands[0], constants),
      get_const(inst.operands[1], constants),
    ) {
    (Some(I32(a)), Some(I32(b))) =>
      if b == 0 {
        None
      } else {
        let result = (a.reinterpret_as_uint() % b.reinterpret_as_uint())
          |> UInt32::reinterpret_as_int
        Some(I32(result))
      }
    (Some(I64(a)), Some(I64(b))) =>
      if b == 0L {
        None
      } else {
        let result = (a.reinterpret_as_uint64() % b.reinterpret_as_uint64())
          |> UInt64::reinterpret_as_int64
        Some(I64(result))
      }
    _ => None
  }
}

///|
/// Evaluate i32 comparison
fn eval_icmp_i32(cc : @milkir.IntCC, a : Int32, b : Int32) -> Bool {
  match cc {
    Eq => a == b
    Ne => a != b
    Slt => a < b
    Sle => a <= b
    Sgt => a > b
    Sge => a >= b
    Ult => a.reinterpret_as_uint() < b.reinterpret_as_uint()
    Ule => a.reinterpret_as_uint() <= b.reinterpret_as_uint()
    Ugt => a.reinterpret_as_uint() > b.reinterpret_as_uint()
    Uge => a.reinterpret_as_uint() >= b.reinterpret_as_uint()
  }
}

///|
/// Evaluate i64 comparison
fn eval_icmp_i64(cc : @milkir.IntCC, a : Int64, b : Int64) -> Bool {
  match cc {
    Eq => a == b
    Ne => a != b
    Slt => a < b
    Sle => a <= b
    Sgt => a > b
    Sge => a >= b
    Ult => a.reinterpret_as_uint64() < b.reinterpret_as_uint64()
    Ule => a.reinterpret_as_uint64() <= b.reinterpret_as_uint64()
    Ugt => a.reinterpret_as_uint64() > b.reinterpret_as_uint64()
    Uge => a.reinterpret_as_uint64() >= b.reinterpret_as_uint64()
  }
}

// ============ Copy Propagation ============

///|
/// Alias/copy canonicalization pass.
/// Resolves visible copy chains along the dominator tree and rewrites operands
/// to canonical values (Cranelift analogue: `resolve_all_aliases()`).
pub fn canonicalize_aliases(func : @milkir.Function) -> OptResult {
  canonicalize_aliases_with_analysis(func, None)
}

///|
fn canonicalize_aliases_with_analysis(
  func : @milkir.Function,
  known_analysis : FunctionAnalysis?,
  has_copy? : Bool,
) -> OptResult {
  let result = OptResult()
  if !has_copy.unwrap_or_else(() => {
      func.blocks.any(block => {
        block
        .instruction_ids()
        .any(id => func.instruction_at(id).opcode is Scalar(Copy))
      })
    }) {
    return result
  }
  let analysis = match known_analysis {
    Some(existing) => existing
    None => FunctionAnalysis::build(func)
  }
  // Active alias environment for the current dominator-tree path.
  let aliases : Array[@milkir.Value?] = Array::make(func.next_value_id, None)
  let alias_stack : Array[Int32] = []
  fn enter(block_id : Int32) -> (Int32, Bool) {
    let idx = analysis.block_idx[block_id]
    let block = func.blocks[idx]
    // Record stack depth so aliases introduced in this block pop on exit.
    let marker = alias_stack.length()
    for inst_id in block.instruction_ids() {
      let inst = func.instruction_at(inst_id)
      // Canonicalize operands through currently visible alias chain.
      for i, op in inst.operands {
        guard aliases[op.id] is Some(source) else { continue }
        let resolved = resolve_copy(source, aliases)
        if resolved.id != op.id {
          inst.operands[i] = resolved
          result.mark_changed()
        }
      }
      // If this instruction defines a copy, make its destination an alias.
      if inst.opcode is Scalar(Copy) &&
        inst.first_result() is Some(dest) &&
        inst.operands.length() > 0 {
        aliases[dest.id] = Some(inst.operands[0])
        alias_stack.push(dest.id)
      }
    }
    // Canonicalize terminator operands as well.
    if block.terminator is Some(term) &&
      rewrite_terminator_values(term, value => resolve_copy(value, aliases))
      is Some(updated) {
      block.set_terminator(updated, metadata=block.terminator_metadata())
      result.mark_changed()
    }
    (marker, true)
  }

  // Walk dominated children, then pop this block's aliases.
  if analysis.cfg.is_valid(0) {
    @milkir.visit_dominator_tree(analysis.domtree, 0, enter, fn(marker) {
      while alias_stack.length() > marker {
        aliases[alias_stack.pop().unwrap()] = None
      }
    })
  }
  result
}

///|
/// Resolve a value through copy chain
fn resolve_copy(
  v : @milkir.Value,
  copies : Array[@milkir.Value?],
) -> @milkir.Value {
  let mut current = v
  while copies[current.id] is Some(source) {
    current = source
  }
  current
}
