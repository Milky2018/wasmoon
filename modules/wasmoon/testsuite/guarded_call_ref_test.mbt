///|
test "guarded scalar reference calls preserve hits misses and null traps" {
  let source =
    #|(module
    #| (type $t (func (param i32) (result i32)))
    #| (func $fast (type $t) local.get 0 i32.const 1 i32.add)
    #| (func $other (type $t)
    #|   local.get 0 if (result i32)
    #|     local.get 0 i32.const 2 i32.add
    #|   else i32.const 99 end)
    #| (elem declare func $fast $other)
    #| (func (export "test") (param $which i32) (result i32)
    #|   (local $f (ref null $t))
    #|   local.get $which i32.const 2 i32.eq
    #|   if (result (ref null $t)) ref.null $t
    #|   else local.get $which
    #|     if (result (ref $t)) ref.func $fast else ref.func $other end
    #|   end local.set $f
    #|   i32.const 40 local.get $f call_ref $t))
  for level in [0, 2, 3] {
    for which in [0, 1] {
      assert_true(
        @testsuite.compare_result_is_match(
          @testsuite.compare_jit_interp_with_opt_level(
            source,
            "test",
            [I32(which)],
            level,
          ),
        ),
      )
    }
    assert_true(
      @testsuite.compare_result_errors_contain(
        @testsuite.compare_jit_interp_with_opt_level(
          source,
          "test",
          [I32(2)],
          level,
        ),
        "null",
      ),
    )
  }
}

///|
test "reference loop versions retain zero trips allocation order and indirect misses" {
  let source =
    #|(module
    #| (type $t (func (param i32) (result i32)))
    #| (type $box (struct (field i32)))
    #| (func $fast (type $t) local.get 0 i32.const 1 i32.add)
    #| (func $other (type $t)
    #|   local.get 0 if (result i32)
    #|     local.get 0 i32.const 2 i32.add
    #|   else i32.const 99 end)
    #| (elem declare func $fast $other)
    #| (func (export "test") (param $which i32) (param $count i32) (result i32)
    #|   (local $f (ref null $t)) (local $i i32) (local $sum i32)
    #|   local.get $which i32.const 2 i32.eq
    #|   if (result (ref null $t)) ref.null $t
    #|   else local.get $which
    #|     if (result (ref $t)) ref.func $fast else ref.func $other end
    #|   end local.set $f
    #|   block $exit loop $loop
    #|     local.get $i local.get $count i32.ge_s br_if $exit
    #|     local.get $i struct.new $box drop
    #|     local.get $sum local.get $f call_ref $t local.set $sum
    #|     local.get $i i32.const 1 i32.add local.set $i
    #|     br $loop
    #|   end end local.get $sum))
  for level in [0, 2, 3] {
    for (which, count) in [(0, 0), (1, 0), (2, 0), (0, 32), (1, 32)] {
      assert_true(
        @testsuite.compare_result_is_match(
          @testsuite.compare_jit_interp_with_opt_level(
            source,
            "test",
            [I32(which), I32(count)],
            level,
          ),
        ),
      )
    }
    assert_true(
      @testsuite.compare_result_errors_contain(
        @testsuite.compare_jit_interp_with_opt_level(
          source,
          "test",
          [I32(2), I32(3)],
          level,
        ),
        "null",
      ),
    )
  }
}

///|
test "guarded getter retains null checks on the hit and executes the actual miss" {
  let source =
    #|(module
    #| (type $b (struct (field i32)))
    #| (type $t (func (param (ref null $b)) (result i32)))
    #| (func $get (type $t) local.get 0 struct.get $b 0)
    #| (func $miss (type $t) local.get 0 ref.is_null if (result i32) i32.const 7 else i32.const 8 end)
    #| (elem declare func $get $miss)
    #| (func (export "test") (param $hit i32) (param $nil i32) (result i32)
    #|   local.get $nil if (result (ref null $b)) ref.null $b else i32.const 42 struct.new $b end
    #|   local.get $hit if (result (ref $t)) ref.func $get else ref.func $miss end
    #|   call_ref $t)
    #| (func (export "getter") (param $nil i32) (result i32)
    #|   local.get $nil if (result (ref null $b)) ref.null $b else i32.const 42 struct.new $b end
    #|   ref.func $get call_ref $t))
  for (hit, nil) in [(0, 0), (0, 1), (1, 0), (1, 1)] {
    let result = @testsuite.compare_jit_interp_with_opt_level(
      source,
      "test",
      [I32(hit), I32(nil)],
      2,
    )
    if hit == 1 && nil == 1 {
      assert_true(@testsuite.compare_result_errors_contain(result, "null"))
    } else {
      assert_true(@testsuite.compare_result_is_match(result))
    }
  }
  for nil in [0, 1] {
    let result = @testsuite.compare_jit_interp_with_opt_level(
      source,
      "getter",
      [I32(nil)],
      2,
    )
    if nil == 1 {
      assert_true(@testsuite.compare_result_errors_contain(result, "null"))
    } else {
      assert_true(@testsuite.compare_result_is_match(result))
    }
  }
}

///|
test "guarded identity call returns directly to the loop header" {
  let source =
    #|(module
    #| (type $t (func (param i32) (result i32)))
    #| (func $id (type $t) local.get 0)
    #| (elem declare func $id)
    #| (func $run (param $f (ref $t)) (result i32) (local $i i32)
    #|   block $exit loop $loop
    #|     local.get $i i32.const 5 i32.ge_s br_if $exit
    #|     local.get $i i32.const 1 i32.add local.get $f call_ref $t local.set $i
    #|     br $loop
    #|   end end local.get $i)
    #| (func (export "test") (result i32) ref.func $id call $run))
  for level in [2, 3] {
    let result = @testsuite.compare_jit_interp_with_opt_level(
      source,
      "test",
      [],
      level,
    )
    assert_true(@testsuite.compare_result_is_match(result))
  }
}
