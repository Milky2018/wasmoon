///|
priv struct ReachableFunctions {
  imports : Int32
  selected : Array[Bool]
  pending : Array[Int32]
  pending_tables : Map[Int32, Map[Int32, Int32]]
}

///|
fn ReachableFunctions::mark(self : ReachableFunctions, index : Int32) -> Unit {
  let local_index = index - self.imports
  if local_index >= 0 &&
    local_index < self.selected.length() &&
    !self.selected[local_index] {
    self.selected[local_index] = true
    self.pending.push(local_index)
  }
}

///|
fn ReachableFunctions::visit(
  self : ReachableFunctions,
  instructions : ArrayView[@types.Instruction],
) -> Unit {
  for instruction in instructions {
    match instruction {
      Call(index) | ReturnCall(index) | RefFunc(index) => self.mark(index)
      CallIndirect(_, table_idx) | ReturnCallIndirect(_, table_idx) =>
        if self.pending_tables.remove_and_get(table_idx) is Some(slots) {
          for target in slots.values() {
            self.mark(target)
          }
        }
      Block(_, body) | Loop(_, body) | TryTable(_, _, body) => self.visit(body)
      If(_, then_body, else_body) => {
        self.visit(then_body)
        self.visit(else_body)
      }
      _ => ()
    }
  }
}

///|
fn ReachableFunctions::drain(
  self : ReachableFunctions,
  codes : Array[@types.FunctionCode],
) -> Unit {
  for cursor = 0; cursor < self.pending.length(); {
    self.visit(codes[self.pending[cursor]].body)
    continue cursor + 1
  }
}

///|
fn ReachableFunctions::seed_module_roots(
  self : ReachableFunctions,
  mod_ : @types.Module,
  roots : ArrayView[Int32],
) -> Unit {
  for index in roots {
    self.mark(index)
  }
  if mod_.start is Some(index) {
    self.mark(index)
  }
  for global in mod_.globals {
    self.visit(global.init)
  }
  for table in mod_.tables {
    if table.init is Some(initializer) {
      self.visit(initializer)
    }
  }
  for element in mod_.elems {
    if element.mode is Active(_, offset) {
      self.visit(offset)
    }
    for initializer in element.init {
      self.visit(initializer)
    }
  }
}

///|
/// Select entry roots, initialization roots, and their transitive callees.
pub fn build_compile_mask(
  mod_ : @types.Module,
  roots : ArrayView[Int32],
) -> Array[Bool]? {
  let reachable : ReachableFunctions = {
    imports: @types.count_func_imports(mod_.imports),
    selected: Array::make(mod_.codes.length(), false),
    pending: [],
    pending_tables: Map([]),
  }
  reachable.seed_module_roots(mod_, roots)
  reachable.drain(mod_.codes)
  let count = reachable.pending.length()
  if count == 0 || count == reachable.selected.length() {
    None
  } else {
    Some(reachable.selected)
  }
}

///|
/// Expand an explicit local-function compile mask across direct calls,
/// `ref.func`, and (when `closed_table` is true) private-table indirect calls.
fn reachable_compiled_codes(
  mod_ : @types.Module,
  local_compile_mask : Array[Bool]?,
  closed_table~ : Bool = false,
) -> Array[Bool] {
  let num_codes = mod_.codes.length()
  let roots = match local_compile_mask {
    Some(mask) if mask.length() == num_codes && mask.any(b => b) => mask
    _ => return Array::make(num_codes, true)
  }
  let selected = roots.copy()
  let pending : Array[Int32] = []
  for i, included in selected {
    if included {
      pending.push(i)
    }
  }
  let reachable : ReachableFunctions = {
    imports: @types.count_func_imports(mod_.imports),
    selected,
    pending,
    pending_tables: if closed_table {
      private_tables(mod_)
    } else {
      Map([])
    },
  }
  reachable.drain(mod_.codes)
  reachable.selected
}

///|
/// Collect all exported function indices from declaration sections without
/// inspecting Section-10 function bodies.
pub fn export_compile_roots(mod_ : @types.Module) -> Array[Int32] {
  let roots : Array[Int32] = []
  for exported in mod_.exports {
    if exported.desc is Func(index) {
      roots.push(index)
    }
  }
  roots
}

///|
fn canonicalize_compile_roots(roots : ArrayView[Int32]) -> Array[Int32] {
  let sorted = roots.to_owned()
  sorted.sort()
  let deduped : Array[Int32] = Array(capacity=sorted.length())
  for root in sorted {
    if deduped.last() != Some(root) {
      deduped.push(root)
    }
  }
  deduped
}

///|
pub fn use_closed_table(mod_ : @types.Module, closed_store~ : Bool) -> Bool {
  closed_store && standalone_table_candidate(mod_)
}

///|
/// Find the index of an exported function
pub fn find_exported_func_idx(
  mod_ : @types.Module,
  func_name : String,
) -> Int32? {
  for exp in mod_.exports {
    if exp.name == func_name && exp.desc is Func(idx) {
      return Some(idx)
    }
  }
  None
}
