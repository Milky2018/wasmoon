///|
fn is_dead_formbt_allocation_or_scalar(op : @milkir.Opcode) -> Bool {
  match op {
    Scalar(Copy | IntConst(_) | FloatConst32(_) | FloatConst64(_)) => true
    _ =>
      @wasm_milkir.decode_opcode(op)
      is Some(StructNew(_) | StructNewDefault(_) | GetFuncRef(_))
  }
}

///|
/// Under `--formbt`, eliminate dead Wasm-GC struct allocations, function
/// reference lookups, and pure scalar copies/constants whose results have no
/// remaining uses after scalarization and guarded loop specialization.
fn eliminate_dead_formbt_values(function : @milkir.Function) -> Bool {
  let mut any_changed = false
  for _ in 0..<4 {
    let uses = @generic.compute_use_counts(function)
    let mut round_changed = false
    for block in function.blocks {
      let mut has_dead = false
      for id in block.instruction_ids() {
        let inst = function.instruction_by_id(id).unwrap()
        if inst.results is [res] &&
          uses.get(res.id).unwrap_or(0) == 0 &&
          is_dead_formbt_allocation_or_scalar(inst.opcode) {
          has_dead = true
          break
        }
      }
      if has_dead {
        block.retain_instruction_ids(id => {
          let inst = function.instruction_by_id(id).unwrap()
          !(inst.results is [res] &&
          uses.get(res.id).unwrap_or(0) == 0 &&
          is_dead_formbt_allocation_or_scalar(inst.opcode))
        })
        round_changed = true
      }
    }
    if !round_changed {
      break
    }
    any_changed = true
  }
  any_changed
}

///|
fn evict_known_field(
  known : Map[(Int32, Int32), @milkir.Value],
  field : Int32,
) -> Unit {
  let stale : Array[(Int32, Int32)] = []
  for key, _ in known {
    if key.1 == field {
      stale.push(key)
    }
  }
  for key in stale {
    known.remove(key)
  }
}

///|
/// Forward dominating full-width `StructSet` / `StructGet` field values within
/// a single basic block while respecting subtyping field invalidation.
fn forward_block_struct_fields(
  function : @milkir.Function,
  context : @wasm_milkir.WasmValidationContext,
) -> Bool {
  let mut changed = false
  for block in function.blocks {
    let known : Map[(Int32, Int32), @milkir.Value] = Map([])
    for id in block.instruction_ids() {
      let inst = function.instruction_by_id(id).unwrap()
      match @wasm_milkir.decode_opcode(inst.opcode) {
        Some(StructSet(type_idx, field)) if inst.args is [obj, val] => {
          let root_obj = unwrap_value_copies(function, obj)
          evict_known_field(known, field)
          if context.struct_field(type_idx, field) is Some(contract) &&
            contract.storage is Value(storage_ty) &&
            val.ty == storage_ty {
            known[(root_obj.id, field)] = val
          }
        }
        Some(StructGet(type_idx, field)) if inst.args is [obj] &&
          inst.results is [res] => {
          let root_obj = unwrap_value_copies(function, obj)
          match known.get((root_obj.id, field)) {
            Some(val) if val.ty == res.ty => {
              inst.set_opcode(Scalar(Copy))
              inst.args.clear()
              inst.args.push(val)
              changed = true
            }
            _ =>
              if context.struct_field(type_idx, field) is Some(contract) &&
                contract.storage is Value(storage_ty) &&
                res.ty == storage_ty {
                known[(root_obj.id, field)] = res
              }
          }
        }
        _ => {
          let eff = @effects.analyze(inst.opcode)
          if !eff.preserves_struct_values() {
            known.clear()
          } else if eff.write is Some(StructField(_, written_field)) {
            evict_known_field(known, written_field)
          }
        }
      }
    }
  }
  changed
}
