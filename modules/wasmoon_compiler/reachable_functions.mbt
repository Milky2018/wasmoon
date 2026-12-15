///|
priv struct ReachableFunctions {
  imports : Int32
  selected : Array[Bool]
  pending : Array[Int32]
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
/// Select entry roots, initialization roots, and their transitive callees.
pub fn build_compile_mask(
  mod_ : @types.Module,
  roots : ArrayView[Int32],
) -> Array[Bool]? {
  let reachable : ReachableFunctions = {
    imports: @types.count_func_imports(mod_.imports),
    selected: Array::make(mod_.codes.length(), false),
    pending: [],
  }
  for index in roots {
    reachable.mark(index)
  }
  if mod_.start is Some(index) {
    reachable.mark(index)
  }
  for global in mod_.globals {
    reachable.visit(global.init)
  }
  for table in mod_.tables {
    if table.init is Some(initializer) {
      reachable.visit(initializer)
    }
  }
  for element in mod_.elems {
    if element.mode is Active(_, offset) {
      reachable.visit(offset)
    }
    for initializer in element.init {
      reachable.visit(initializer)
    }
  }
  for cursor = 0; cursor < reachable.pending.length(); {
    reachable.visit(mod_.codes[reachable.pending[cursor]].body)
    continue cursor + 1
  }
  let count = reachable.pending.length()
  if count == 0 || count == reachable.selected.length() {
    None
  } else {
    Some(reachable.selected)
  }
}

///|
pub fn use_closed_table(
  mod_ : @types.Module,
  closed_store~ : Bool,
  opt_level~ : Int32,
) -> Bool {
  closed_store &&
  normalize_opt_level(opt_level) >= 2 &&
  standalone_table_candidate(mod_)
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
