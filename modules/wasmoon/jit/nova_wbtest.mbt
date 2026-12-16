///|
fn lazy_module(
  source : String,
  budget~ : Int32? = None,
  enable_cancellation~ : Bool = false,
) -> JITModule raise Error {
  let mod_ = @wat.parse(source)
  let validated = @validator.ValidatedModule::new(mod_)
  let compiler = @compiler.NovaCompiler::prepare(
    validated,
    @compiler.host_native_target(),
    enable_cancellation~,
  )
  let signatures = mod_.funcs.map(t => {
    let ft = mod_.validated_func_type_at(t)
    (ft.params[:].to_owned(), ft.results[:].to_owned())
  })
  let jm = JITModule::load_nova(
    compiler,
    signatures,
    _ => UnsupportedImportFunction,
    budget~,
  )
  jm.set_hostcall_frame_callback(_ => HostcallTrap(3))
  jm
}

///|
test "Nova lazy entry and promotion" {
  let wat =
    #|(module
    #|  (func $add (param i32) (result i32) local.get 0 i32.const 2 i32.add)
    #|  (func (param i32) (result i32) local.get 0 call $add))
  let jm = lazy_module(wat, budget=Some(1))
  defer jm.close()
  let f = jm.get_func(1).unwrap()
  let entry = jm.get_func_ptr(1)
  assert_eq(jm.nova_counts(), (0, 0))
  assert_eq(jm.call_with_context(f, [40L]), [42L])
  assert_eq(jm.nova_counts(), (2, 0))
  assert_eq(jm.call_with_context(f, [41L]), [43L])
  assert_eq(jm.nova_counts(), (2, 2))
  assert_eq(jm.get_func_ptr(1), entry)
}

///|
test "Nova compiles only taken paths, including a sparse module" {
  let unused = "(func f32.const 3 drop)"
  let wat = "(module (func (export \"run\") i32.const 0 if call 1 end)" +
    Array::make(2000, unused).join("") +
    ")"
  let jm = lazy_module(wat)
  defer jm.close()
  for _ in 0..<2 {
    assert_eq(jm.call_with_context(jm.get_func(0).unwrap(), []), [])
  }
  assert_eq(jm.nova_counts(), (1, 0))
}

///|
test "Nova charges returns after recursive calls unwind" {
  let wat =
    #|(module (func $f (param i32)
    #|  local.get 0 if local.get 0 i32.const 1 i32.sub call $f end))
  let jm = lazy_module(wat, budget=Some(1))
  defer jm.close()
  let f = jm.get_func(0).unwrap()
  assert_eq(jm.call_with_context(f, [4L]), [])
  assert_eq(jm.nova_counts(), (1, 0))
  assert_eq(jm.call_with_context(f, [4L]), [])
  assert_eq(jm.nova_counts(), (1, 1))
}

///|
test "Nova charges emitted bytes on returns and taken backedges with a quarter-budget cap" {
  let large = Array::make(700, "i32.const 1 local.set 1 ").join("")
  // A large body costs 5000 per checkpoint. The fifth debit overshoots by 4999.
  for
    (body, trips, calls, promoted) in [
      ("", 5L, 5, 0),
      (large, 1L, 5, 1),
      (large, 5L, 1, 1),
    ] {
    let wat =
      #|(module (func (param i32) (local i32)
      $|  loop \{body}
      #|    local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0
      #|  end return))
    let jm = lazy_module(wat, budget=Some(20_001))
    defer jm.close()
    let f = jm.get_func(0).unwrap()
    for _ in 0..<calls {
      assert_eq(jm.call_with_context(f, [trips]), [])
      assert_eq(jm.nova_counts(), (1, 0))
    }
    assert_eq(jm.call_with_context(f, [1L]), [])
    assert_eq(jm.nova_counts(), (1, promoted))
  }
}

///|
test "Nova backedges trigger promotion only on reentry" {
  let wat =
    #|(module (func (param i32) (result i32)
    #|  loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end
    #|  local.get 0))
  let jm = lazy_module(wat, budget=Some(10))
  defer jm.close()
  let f = jm.get_func(0).unwrap()
  assert_eq(jm.call_with_context(f, [100L]), [0L])
  assert_eq(jm.nova_counts(), (1, 0))
  assert_eq(jm.call_with_context(f, [5L]), [0L])
  assert_eq(jm.nova_counts(), (1, 1))
}

///|
test "Nova preserves direct calls for each caller and callee tier combination" {
  let wat =
    #|(module (func $inc (param i32) (result i32) local.get 0 i32.const 1 i32.add)
    #|  (func (param i32) (result i32)
    #|    local.get 0 if (result i32) local.get 0 call $inc else i32.const 0 end))
  for hot_caller in [false, true] {
    for hot_callee in [false, true] {
      let jm = lazy_module(wat, budget=Some(1))
      defer jm.close()
      let caller = jm.get_func(1).unwrap()
      let callee = jm.get_func(0).unwrap()
      if hot_caller {
        assert_eq(jm.call_with_context(caller, [0L]), [0L])
      }
      if hot_callee {
        assert_eq(jm.call_with_context(callee, [5L]), [6L])
      }
      assert_eq(jm.call_with_context(caller, [41L]), [42L])
      let count = (if hot_caller { 1 } else { 0 }) +
        (if hot_callee { 1 } else { 0 })
      assert_eq(jm.nova_counts(), (2, count))
      assert_eq(jm.call_with_context(caller, [42L]), [43L])
      assert_eq(jm.nova_counts(), (2, 2))
    }
  }
}

///|
test "Nova direct calls bind final bodies and follow later promotions through slots" {
  for op in ["call", "return_call"] {
    let wat =
      #|(module (func $inc (param i32) (result i32) local.get 0 i32.const 1 i32.add)
      $|  (func (param i32) (result i32) local.get 0 \{op} $inc))
    let jm = lazy_module(wat, budget=Some(1))
    defer jm.close()
    let caller = jm.get_func(1).unwrap()
    let stable = jm.get_func_ptr(0)
    let images = jm.nova.unwrap().images
    assert_eq(jm.call_with_context(caller, [40L]), [41L])
    assert_eq(jm.call_with_context(caller, [41L]), [42L])
    assert_eq(jm.nova_counts(), (2, 2))
    // The caller was promoted first. Neither version needs a dispatch stub.
    assert_true(images[0].imports().is_empty())
    assert_true(images[2].imports().is_empty())
    assert_eq(jm.call_with_context(caller, [42L]), [43L])
    assert_eq(jm.get_func_ptr(0), stable)
    assert_eq(jm.context.unwrap().ctx.func_ptr(0), stable)

    let other = lazy_module(wat, budget=Some(1))
    defer other.close()
    let inc = other.get_func(0).unwrap()
    let run = other.get_func(1).unwrap()
    for _ in 0..<2 {
      assert_eq(other.call_with_context(inc, [0L]), [1L])
    }
    let installed = other.nova.unwrap().images
    let body = installed[1].functions()[0].entry_address()
    assert_not_eq(body, other.get_func_ptr(0))
    for _ in 0..<2 {
      assert_eq(other.call_with_context(run, [41L]), [42L])
      assert_eq(installed.last().unwrap().entry_address(0), Some(body))
    }
  }
}

///|
test "Nova loop polls cancellation with tiering disabled" {
  let wat =
    #|(module (func (param i32) (result i32)
    #|  loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end
    #|  local.get 0))
  let jm = lazy_module(wat, enable_cancellation=true)
  defer jm.close()
  let f = jm.get_func(0).unwrap()
  let mut polls = 0
  let result = jm.call_with_context_controlled(
    f,
    [1000000L],
    cancel=Some(fn() {
      polls += 1
      polls >= 5
    }),
  )
  assert_true(result is Cancelled)
  assert_eq(jm.nova_counts(), (1, 0))
  assert_eq(jm.call_with_context(f, [4L]), [0L])
}
