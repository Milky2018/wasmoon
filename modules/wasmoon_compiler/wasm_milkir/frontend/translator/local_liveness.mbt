// Each region has a label (the header of a loop or the continuation of a
// block, if, or try_table). Region zero is the implicit function label.

///|
priv struct LocalRegion {
  parent : Int32
  mut subtree_end : Int32
  params : Array[Int32]
}

///|
priv enum LocalTransfer {
  ReadAll
  Jump(Int32)
  Branch(Int32)
  BlockEnd(Int32)
  LoopStart(Int32)
  ElseStart(Int32)
  IfStart(Int32)
}

///|
/// Position between control transfers. A write records the region it defines.
#valtype
priv struct LocalAccess {
  position : Int32
  bit : UInt64
  written_in : Int32?
}

///|
priv enum RegionWork {
  Body(ArrayView[@types.Instruction])
  Else(Int32)
  End(Int32, is_loop~ : Bool, in_try~ : Bool)
}

///|
/// Record just the instructions that affect local liveness, in source order.
/// An explicit traversal stack keeps the analysis independent of nesting depth.
fn plan_local_regions(
  body : ArrayView[@types.Instruction],
  local_count : Int32,
  osr : OsrEntry?,
) -> Array[LocalRegion] {
  if !body.any(instr => {
      instr is (Block(_, _) | Loop(_, _) | If(_, _, _) | TryTable(_, _, _))
    }) {
    return []
  }
  let regions : Array[LocalRegion] = [
    { parent: 0, subtree_end: 1, params: [], },
  ]
  let transfers : Array[LocalTransfer] = []
  let words : Array[Array[LocalAccess]] = Array::makei(
    (local_count + 63) / 64,
    _ => [],
  )
  fn access(idx : Int32, written_in : Int32?) -> Unit {
    words[idx / 64].push({
      position: transfers.length(),
      bit: 1UL << (idx % 64),
      written_in,
    })
  }
  let labels = [0]
  let mut try_depth = 0
  fn label(depth : Int32) -> Int32 {
    labels[labels.length() - 1 - depth]
  }
  let work : Array[RegionWork] = [Body(body)]
  let mut ordinal = 0
  while work.pop() is Some(item) {
    match item {
      End(region, is_loop~, in_try~) => {
        labels.pop() |> ignore
        regions[region].subtree_end = regions.length()
        if !is_loop {
          transfers.push(BlockEnd(region))
        }
        if in_try {
          try_depth -= 1
        }
      }
      Else(region) => transfers.push(ElseStart(region))
      Body(instrs) =>
        for i, instr in instrs {
          ordinal += 1
          match instr {
            Block(_, body)
            | Loop(_, body)
            | TryTable(_, _, body)
            | If(_, body, _) => {
              let region = regions.length()
              if osr is Some(entry) && entry.ordinal == ordinal {
                entry.region = region
              }
              regions.push({
                parent: labels.last().unwrap(),
                subtree_end: 0,
                params: [],
              })
              labels.push(region)
              work.push(Body(instrs[i + 1:]))
              let is_loop = instr is Loop(_, _)
              let in_try = instr is TryTable(_, _, _)
              work.push(End(region, is_loop~, in_try~))
              if is_loop {
                transfers.push(LoopStart(region))
              }
              if instr is If(_, _, other) {
                transfers.push(IfStart(region))
                work.push(Body(other))
                work.push(Else(region))
              }
              if in_try {
                try_depth += 1
              }
              work.push(Body(body))
              break
            }
            LocalGet(idx) => access(idx, None)
            LocalSet(idx) | LocalTee(idx) =>
              access(idx, Some(labels.last().unwrap()))
            Br(depth) => transfers.push(Jump(label(depth)))
            BrIf(depth)
            | BrOnNull(depth)
            | BrOnNonNull(depth)
            | BrOnCast(depth, _, _)
            | BrOnCastFail(depth, _, _) => transfers.push(Branch(label(depth)))
            BrTable(targets, default_) => {
              for target in targets {
                transfers.push(Branch(label(target)))
              }
              transfers.push(Jump(label(default_)))
            }
            // Exception dispatch restores locals from spills. Every spilling
            // operation in a try reads all locals, including on a throwing edge.
            Resume(_, handlers)
            | ResumeThrow(_, _, handlers)
            | ResumeThrowRef(_, handlers) => {
              for handler in handlers {
                if handler is OnLabel(_, depth) {
                  transfers.push(Branch(label(depth)))
                }
              }
              if try_depth > 0 {
                transfers.push(ReadAll)
              }
            }
            ReturnCall(_)
            | ReturnCallIndirect(_, _)
            | ReturnCallRef(_)
            | Throw(_)
            | ThrowRef => {
              if try_depth > 0 {
                transfers.push(ReadAll)
              }
              transfers.push(Jump(0))
            }
            Return | Unreachable => transfers.push(Jump(0))
            Call(_)
            | CallIndirect(_, _)
            | CallRef(_)
            | Suspend(_)
            | Switch(_, _) => if try_depth > 0 { transfers.push(ReadAll) }
            _ => ()
          }
        }
    }
  }
  for word, accesses in words {
    if osr is Some(_) ||
      accesses.any(access => access.written_in is Some(region) && region != 0) {
      solve_local_word(transfers, regions, word, accesses, osr)
    }
  }
  regions
}

///|
/// Solve 64 independent locals at a time. A backward sweep encounters every
/// forward branch target before its uses. Only back edges can require another
/// sweep. The sets grow monotonically from empty until loop headers stabilize.
fn solve_local_word(
  transfers : Array[LocalTransfer],
  regions : Array[LocalRegion],
  word : Int32,
  accesses : Array[LocalAccess],
  osr : OsrEntry?,
) -> Unit {
  let written = Array::make(regions.length(), 0UL)
  // The OSR edge can supply a different value for every live local,
  // including locals otherwise invariant across enclosing loops.
  if osr is Some(entry) {
    written[entry.region] = 0UL.lnot()
  }
  for access in accesses {
    if access.written_in is Some(region) {
      written[region] = written[region] | access.bit
    }
  }
  for i = regions.length() - 1; i > 0; i = i - 1 {
    written[regions[i].parent] = written[regions[i].parent] | written[i]
  }
  let targets = Array::make(regions.length(), 0UL)
  let else_inputs = Array::make(regions.length(), 0UL)
  for ;; {
    let mut live = 0UL
    let mut changed = false
    let mut next = accesses.length() - 1
    for position = transfers.length(); position >= 0; position = position - 1 {
      while next >= 0 && accesses[next].position == position {
        let access = accesses[next]
        live = if access.written_in is Some(_) {
          live & access.bit.lnot()
        } else {
          live | access.bit
        }
        next -= 1
      }
      if position == 0 {
        break
      }
      match transfers[position - 1] {
        ReadAll => live = 0UL.lnot()
        Jump(region) => live = targets[region]
        Branch(region) => live = live | targets[region]
        BlockEnd(region) => targets[region] = live
        ElseStart(region) => {
          else_inputs[region] = live
          live = targets[region]
        }
        IfStart(region) => live = live | else_inputs[region]
        LoopStart(region) =>
          if live != targets[region] {
            targets[region] = live
            changed = true
          }
      }
    }
    if !changed {
      break
    }
  }
  for i in 1..<regions.length() {
    let mut bits = written[i] & targets[i]
    while bits != 0UL {
      regions[i].params.push(word * 64 + bits.ctz())
      bits = bits & (bits - 1UL)
    }
  }
}
