///|
test "dense live-set reads retain missing-word and negative-id behavior" {
  let rows = new_liveness_sets(2, Some(2))
  let set = rows[0]
  set.set(0, true)
  set.set(64, true)
  set.set(128, true)
  inspect(rows[1].word(0), content="0")
  inspect(set.word(-1), content="0")
  inspect(set.word(0), content="1")
  inspect(set.word(1), content="1")
  inspect(set.word(2), content="0")
  inspect(set.contains(-1), content="false")
  inspect(set.contains(128), content="false")
}
