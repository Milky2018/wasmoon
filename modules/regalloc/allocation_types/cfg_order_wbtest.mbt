///|
test "plan verifier CFG order handles a 100000-block chain" {
  let block_count = 100000
  let successors : Array[Array[Int32]] = Array::makei(block_count, block => {
    if block + 1 < block_count {
      [block + 1]
    } else {
      []
    }
  })
  let has_predecessor = Array::make(block_count, false)
  for block in 1..<block_count {
    has_predecessor[block] = true
  }
  let order = verification_block_order(successors, has_predecessor)
  debug_inspect(
    (order.length(), order[0], order[block_count - 1]),
    content="(100000, 0, 99999)",
  )
}

///|
test "residency analysis can distinguish an unvisited cycle from seeded blocks" {
  let successors = [[1], [], [3], [2]]
  let has_predecessor = [false, true, true, true]
  debug_inspect(
    verification_block_order(
      successors,
      has_predecessor,
      include_unreachable=false,
    ),
    content="[0, 1]",
  )
  debug_inspect(
    verification_block_order(successors, has_predecessor),
    content="[0, 1, 2, 3]",
  )
}

///|
test "CFG order visits each seeded component once before unrooted cycles" {
  let successors = [[1, 2, 1, -1, 8], [2], [], [4], [3], [6], [], []]
  let has_predecessor = [false, true, true, true, true, false, true, false]
  debug_inspect(
    verification_block_order(successors, has_predecessor),
    content="[7, 5, 6, 0, 1, 2, 3, 4]",
  )
}
