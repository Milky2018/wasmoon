///|
/// Index existing records, not executable targets or type identities. Empty
/// slots are absent keys. Keep storage bounded even for sparse public input;
/// keys outside the indexed interval use the existing sorted lookup.
/// Both publishers supply the nonnegative Store addresses in sorted order.
#cfg(target="native")
fn store_interval_index(
  count : Int32,
  address_at : (Int32) -> Int32,
) -> (Int32, FixedArray[Int32]) {
  let mut first = 2147483647
  let mut last = -1
  let mut run_start = 0
  let mut best_start = 0
  let mut best_span = 0L
  let mut population = 0L
  for i in 0..<count {
    let address = address_at(i)
    if address >= 0 {
      if last < 0 {
        first = address
      }
      if last < 0 || address - 1 > last {
        run_start = address
      }
      let run_span = address.to_int64() - run_start.to_int64() + 1L
      if run_span > best_span {
        best_start = run_start
        best_span = run_span
      }
      last = address
      population += 1L
    }
  }
  let mut span = last.to_int64() - first.to_int64() + 1L
  if population == 0L {
    return (0, [])
  }
  if span > 2147483647L || span > population * 2L {
    // Distant host imports can coexist with a consecutive run of guest functions.
    if best_span < 2L {
      return (0, [])
    }
    first = best_start
    span = best_span
  }
  let positions = FixedArray::make(span.to_int(), 0)
  for i in 0..<count {
    let address = address_at(i)
    if address >= first &&
      address - first < positions.length() &&
      positions[address - first] == 0 {
      // Preserve the first duplicate in the published sorted view.
      positions[address - first] = i + 1
    }
  }
  (first, positions)
}

///|
#cfg(target="wasm")
fn store_interval_index(
  _count : Int32,
  _address_at : (Int32) -> Int32,
) -> (Int32, FixedArray[Int32]) {
  (0, [])
}

///|
fn store_address(value : Int64) -> Int32 {
  if value <= 0L || (value & 0x7000000000000000L) != 0x3000000000000000L {
    return -1
  }
  let address = value & 0x0FFFFFFFFFFFFFFFL
  if address == 0L || address > 0x80000000L {
    -1
  } else {
    (address - 1L).to_int()
  }
}
