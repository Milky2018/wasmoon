///|
test "standalone casts retain null and subtype checks beyond the inline budget" {
  for (target, count) in [("$base", 8), ("$child", 16)] {
    let checks = Array::makei(count, i => {
      "local.get \{i} ref.cast (ref \{target}) drop"
    }).join(" ")
    let params = "anyref ".repeat(count + 1)
    let args = "struct.new_default $child ".repeat(count)
    for
      (last, nullable, expects_trap) in [
        ("struct.new_default $child", "", false),
        ("ref.null any", "null ", false),
        ("ref.null any", "", true),
      ] {
      let wat =
        #|(module
        #| (type $base (sub (struct)))
        #| (type $child (sub final $base (struct)))
        $| (func $check (param \{params}) (result i32)
        $|   \{checks}
        $|   local.get \{count} ref.cast (ref \{nullable}\{target}) ref.is_null)
        $| (func (export "test") (result i32) \{args} \{last} call $check))
      let result = @testsuite.compare_jit_interp(wat, "test", [])
      if expects_trap {
        assert_true(@testsuite.compare_result_errors_contain(result, "cast"))
      } else {
        assert_true(result.matched())
      }
    }
  }
}

///|
test "optimized GC reads respect aliases calls loops and packed writes" {
  let wat =
    #|(module
    #| (type $s (struct (field (mut i32)) (field (mut i32)) (field (mut i8))))
    #| (type $a (array (mut i32)))
    #| (func $mutate (param $p (ref $s))
    #|   (struct.set $s 0 (local.get $p) (i32.const 42)))
    #| (func (export "test") (result i32)
    #|   (local $s (ref $s)) (local $alias (ref $s))
    #|   (local $a (ref $a)) (local $i i32) (local $sum i32)
    #|   (local.set $s (struct.new $s (i32.const 1) (i32.const 0) (i32.const 0)))
    #|   (local.set $alias (local.get $s))
    #|   (local.set $a (array.new $a (i32.const 0) (i32.const 8)))
    #|   (loop $loop
    #|     (local.set $sum (i32.add (local.get $sum) (struct.get $s 0 (local.get $s))))
    #|     (struct.set $s 1 (local.get $s) (local.get $i))
    #|     (array.set $a (local.get $a) (i32.const 0) (local.get $sum))
    #|     (local.set $sum (i32.add (local.get $sum) (struct.get $s 0 (local.get $s))))
    #|     (struct.set $s 0 (local.get $alias) (i32.add (local.get $i) (i32.const 2)))
    #|     (local.set $i (i32.add (local.get $i) (i32.const 1)))
    #|     (br_if $loop (i32.lt_u (local.get $i) (array.len (local.get $a)))))
    #|   (drop (struct.get $s 0 (local.get $s)))
    #|   (call $mutate (local.get $alias))
    #|   (struct.set $s 2 (local.get $s) (i32.const 511))
    #|   (i32.add (local.get $sum)
    #|     (i32.add (struct.get $s 0 (local.get $s))
    #|       (i32.add (struct.get_s $s 2 (local.get $s))
    #|         (struct.get_u $s 2 (local.get $s)))))))
  let result = @testsuite.compare_jit_interp(wat, "test", [])
  assert_true(result.matched())
  debug_inspect(
    @testsuite.run_interp_only(wat, "test", []),
    content="Ok([I32(368)])",
  )
}

///|
test "optimized unused GC reads retain null and array bounds traps" {
  for
    (body, trap) in [
      ("(drop (struct.get $s 0 (ref.null $s))) (i32.const 42)", "null"),
      (
        (
          #|(drop (array.get $a (array.new $a (i32.const 0) (i32.const 0)) (i32.const 0)))
          #|(i32.const 42)
        ),
        "out of bounds",
      ),
    ] {
    let wat =
      #|(module
      #|  (type $s (struct (field i32)))
      #|  (type $a (array (mut i32)))
      $|  (func (export "test") (result i32) \{body})
      #|)
    let result = @testsuite.compare_jit_interp(wat, "test", [])
    assert_true(@testsuite.compare_result_errors_contain(result, trap))
  }
}

///|
test "large struct declarations keep checked access beyond the exact view prefix" {
  let fields = Array::make(17, "(field (mut i32))").join(" ")
  let source =
    $|(module (type $large (struct \{fields}))
    $| (func (export "test") (result i32) (local $p (ref $large))
    $|  struct.new_default $large local.set $p
    $|  local.get $p i32.const 42 struct.set $large 16
    $|  local.get $p struct.get $large 16))
  assert_true(@testsuite.compare_jit_interp(source, "test", []).matched())
}

///|
test "adjacent cast and field read retain subtype, packed load and trap behavior" {
  let source =
    #|(module
    #| (type $base (sub (struct (field i8) (field i64))))
    #| (type $child (sub $base (struct (field i8) (field i64) (field i32))))
    #| (func $read (export "read") (param $object (ref null any)) (result i32)
    #|   local.get $object ref.cast (ref $base) struct.get_s $base 0)
    #| (func (export "test") (param $mode i32) (result i32)
    #|   (local $value (ref $base))
    #|   i32.const 254 i64.const 42 struct.new $base local.set $value
    #|   local.get $value call $read drop
    #|   local.get $value call $read drop
    #|   local.get $mode
    #|   if (result (ref null any))
    #|     local.get $mode i32.const 1 i32.eq
    #|     if (result (ref null any)) ref.null any
    #|     else i32.const 42 ref.i31
    #|     end
    #|   else i32.const 254 i64.const 42 i32.const 0 struct.new $child
    #|   end
    #|   call $read))
  assert_true(@testsuite.compare_jit_interp(source, "test", [I32(0)]).matched())
  assert_eq(@testsuite.run_interp_only(source, "test", [I32(0)]), Ok([I32(-2)]))
  for mode in [1, 2] {
    assert_true(
      @testsuite.compare_result_errors_contain(
        @testsuite.compare_jit_interp(source, "test", [I32(mode)]),
        "cast failure",
      ),
    )
  }
}
