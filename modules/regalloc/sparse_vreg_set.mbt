///|
#valtype
priv struct SparseWord {
  id : Int32
  bits : UInt64
}

///|
priv enum SparseVRegWords {
  Small(Array[SparseWord])
  Large(Map[Int32, UInt64])
}

///|
priv enum SparseVRegSet {
  Sparse(mut words~ : SparseVRegWords)
  Dense(MutArrayView[UInt64])
}

///|
fn SparseVRegSet::SparseVRegSet() -> SparseVRegSet {
  Sparse(words=Small([]))
}

///|
fn new_liveness_sets(
  count : Int32,
  word_count : Int32?,
) -> Array[SparseVRegSet] {
  guard word_count is Some(width) else {
    return Array::makei(count, _ => SparseVRegSet())
  }
  let storage : FixedArray[UInt64] = FixedArray::make(count * width, 0UL)
  Array::makei(count, block => {
    Dense(storage.mut_view(start=block * width, end=(block + 1) * width))
  })
}

///|
fn SparseVRegSet::word(self : SparseVRegSet, word_id : Int32) -> UInt64 {
  match self {
    Sparse(words=Small(entries)) => {
      for entry in entries {
        if entry.id == word_id {
          return entry.bits
        }
      }
      0UL
    }
    Sparse(words=Large(words)) => words.get(word_id).unwrap_or(0UL)
    Dense(words) =>
      if word_id >= 0 && word_id < words.length() {
        words[word_id]
      } else {
        0UL
      }
  }
}

///|
fn SparseVRegSet::set_word(
  self : SparseVRegSet,
  word_id : Int32,
  bits : UInt64,
) -> Unit {
  match self {
    Sparse(words=Small(entries)) as sparse => {
      for index, entry in entries {
        if entry.id == word_id {
          if bits == 0UL {
            entries.remove(index) |> ignore
          } else {
            entries[index] = { id: word_id, bits, }
          }
          return
        }
      }
      if bits == 0UL {
        return
      }
      if entries.length() < 8 {
        entries.push({ id: word_id, bits, })
      } else {
        let words : Map[Int32, UInt64] = Map([])
        for entry in entries {
          words[entry.id] = entry.bits
        }
        words[word_id] = bits
        sparse.words = Large(words)
      }
    }
    Sparse(words=Large(words)) =>
      if bits == 0UL {
        words.remove(word_id)
      } else {
        words[word_id] = bits
      }
    Dense(words) =>
      if word_id >= 0 && word_id < words.length() {
        words[word_id] = bits
      }
  }
}

///|
fn SparseVRegSet::set(self : SparseVRegSet, id : Int32, present : Bool) -> Unit {
  if id < 0 {
    return
  }
  let word_id = id / 64
  let bit = id % 64
  let mask = 1UL << bit
  let old = self.word(word_id)
  self.set_word(word_id, if present { old | mask } else { old & mask.lnot() })
}

///|
fn SparseVRegSet::contains(self : SparseVRegSet, id : Int32) -> Bool {
  if id < 0 {
    return false
  }
  let word_id = id / 64
  let bit = id % 64
  (self.word(word_id) & (1UL << bit)) != 0UL
}

///|
fn SparseVRegSet::merge_word(
  self : SparseVRegSet,
  word_id : Int32,
  bits : UInt64,
) -> Bool {
  if bits == 0UL {
    return false
  }
  let old = self.word(word_id)
  let combined = old | bits
  if combined == old {
    false
  } else {
    self.set_word(word_id, combined)
    true
  }
}

///|
fn SparseVRegSet::union_with(
  self : SparseVRegSet,
  other : SparseVRegSet,
) -> Bool {
  let mut changed = false
  match (self, other) {
    (Dense(destination), Dense(source)) => {
      for word_id in 0..<source.length() {
        let bits = source[word_id]
        let combined = destination[word_id] | bits
        changed = changed || combined != destination[word_id]
        destination[word_id] = combined
      }
      return changed
    }
    _ => ()
  }
  match other {
    Sparse(words=Small(entries)) =>
      for entry in entries {
        if self.merge_word(entry.id, entry.bits) {
          changed = true
        }
      }
    Sparse(words=Large(words)) =>
      for word_id, bits in words {
        if self.merge_word(word_id, bits) {
          changed = true
        }
      }
    Dense(words) =>
      for word_id in 0..<words.length() {
        let bits = words[word_id]
        if self.merge_word(word_id, bits) {
          changed = true
        }
      }
  }
  changed
}

///|
fn SparseVRegSet::union_without(
  self : SparseVRegSet,
  other : SparseVRegSet,
  excluded : SparseVRegSet,
) -> Bool {
  let mut changed = false
  match (self, other, excluded) {
    (Dense(destination), Dense(source), Dense(mask)) => {
      for word_id in 0..<source.length() {
        let bits = source[word_id]
        let combined = destination[word_id] | (bits & mask[word_id].lnot())
        changed = changed || combined != destination[word_id]
        destination[word_id] = combined
      }
      return changed
    }
    _ => ()
  }
  match other {
    Sparse(words=Small(entries)) =>
      for entry in entries {
        if self.merge_word(
            entry.id,
            entry.bits & excluded.word(entry.id).lnot(),
          ) {
          changed = true
        }
      }
    Sparse(words=Large(words)) =>
      for word_id, bits in words {
        if self.merge_word(word_id, bits & excluded.word(word_id).lnot()) {
          changed = true
        }
      }
    Dense(words) =>
      for word_id in 0..<words.length() {
        let bits = words[word_id]
        if self.merge_word(word_id, bits & excluded.word(word_id).lnot()) {
          changed = true
        }
      }
  }
  changed
}

///|
fn SparseVRegSet::write_sorted_values(
  self : SparseVRegSet,
  values : Array[Int32],
) -> Unit {
  values.clear()
  fn append_word(
    values : Array[Int32],
    word_id : Int32,
    bits : UInt64,
  ) -> Unit {
    let mut remaining = bits
    while remaining != 0UL {
      let bit = remaining.ctz()
      values.push(word_id * 64 + bit)
      remaining = remaining & (remaining - 1UL)
    }
  }
  match self {
    Sparse(words=Small(entries)) =>
      for entry in entries {
        append_word(values, entry.id, entry.bits)
      }
    Sparse(words=Large(words)) =>
      for word_id, bits in words {
        append_word(values, word_id, bits)
      }
    Dense(words) => {
      for word_id in 0..<words.length() {
        let bits = words[word_id]
        append_word(values, word_id, bits)
      }
      return
    }
  }
  values.sort_by((a, b) => a - b)
}
