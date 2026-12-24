///|
test "formbt promotion isolates manifests, inlines void leaves, and elides unused GC structs" {
  let bytes = @encoder.encode_bytes(
    @wat.parse(
      (
        #|(module (memory 1)
        #| (type $box (struct (field i32)))
        #| (func $write (param i32 i32)
        #|   local.get 0 local.get 1 i32.store)
        #| (func (param i32)
        #|   local.get 0 struct.new $box drop
        #|   local.get 0 i32.const 7 call $write)
        #| (func (param i32)
        #|   loop
        #|     local.get 0 local.get 0 call $write
        #|     local.get 0 i32.const 4 i32.sub local.tee 0 br_if 0
        #|   end))
      ),
    ),
  )
  let validated = @validator.ValidatedModule::new(@parser.parse_module(bytes))
  for target in [@wasmoon_compiler.AArch64, X64] {
    let untuned = @wasmoon_compiler.NovaCompiler::prepare(
      validated,
      target,
      source_module=Some(bytes),
    )
    let tuned = @wasmoon_compiler.NovaCompiler::prepare(
      validated,
      target,
      source_module=Some(bytes),
      formbt=true,
    )
    let untuned_entry = untuned.compile_entry(1, optimize=true)
    let tuned_entry = tuned.compile_entry(1, optimize=true)
    tuned.compile_entry(2, budget=Some(1)) |> ignore
    let osr_loop = tuned.compile_entry(2, optimize=true, osr_ordinal=1)
    let ordinary_loop = tuned.compile_entry(2, optimize=true, osr_ordinal=0)
    debug_inspect(
      (
        untuned.promotion_manifest() != tuned.promotion_manifest(),
        untuned_entry.imports.map(i => i.function_index),
        untuned_entry.functions[0].relocations.any(r => {
          r.target is External(s) && s.name.contains("gc")
        }),
        tuned_entry.imports.is_empty(),
        tuned_entry.functions[0].relocations.any(r => {
          r.target is External(s) && s.name.contains("gc")
        }),
        osr_loop.imports.is_empty(),
        ordinary_loop.imports.is_empty(),
      ),
      content="(true, [0], true, true, false, true, true)",
    )
  }
}

///|
test "formbt promotion materializes nested call_ref adapters and skips polymorphic types" {
  let monomorphic =
    #|(module
    #| (type $box (struct (field i32)))
    #| (type $fn (func (param (ref struct) i32) (result i32)))
    #| (func $inner (param (ref $box) i32) (result i32)
    #|   local.get 0 struct.get $box 0 local.get 1 i32.div_s)
    #| (func $adapter (type $fn) (param (ref struct) i32) (result i32)
    #|   local.get 0 ref.cast (ref $box) local.get 1 call $inner)
    #| (func (param (ref struct) i32 (ref $fn)) (result i32)
    #|   local.get 0 local.get 1 local.get 2 call_ref $fn))
  let mono_mod = @validator.ValidatedModule::new(@wat.parse(monomorphic))
  let polymorphic =
    #|(module
    #| (type $box (struct (field i32)))
    #| (type $fn (func (param (ref struct) i32) (result i32)))
    #| (elem declare func $adapter $alt)
    #| (func $inner (param (ref $box) i32) (result i32)
    #|   local.get 0 struct.get $box 0 local.get 1 i32.div_s)
    #| (func $adapter (type $fn) (param (ref struct) i32) (result i32)
    #|   local.get 0 ref.cast (ref $box) local.get 1 call $inner)
    #| (func $alt (type $fn) (param (ref struct) i32) (result i32)
    #|   local.get 1 i32.const 1 i32.sub)
    #| (func $seed (result (ref $fn)) ref.func $adapter)
    #| (func (param (ref struct) i32 (ref $fn)) (result i32)
    #|   local.get 0 local.get 1 local.get 2 call_ref $fn))
  let poly_mod = @validator.ValidatedModule::new(@wat.parse(polymorphic))
  for target in [@wasmoon_compiler.AArch64, X64] {
    let untuned = @wasmoon_compiler.NovaCompiler::prepare(mono_mod, target)
    let untuned_fn = untuned.compile_entry(2, optimize=true).functions[0]
    let tuned = @wasmoon_compiler.NovaCompiler::prepare(
      mono_mod,
      target,
      formbt=true,
    )
    let promoted = tuned.compile_entry(2, optimize=true)
    let poly_tuned = @wasmoon_compiler.NovaCompiler::prepare(
      poly_mod,
      target,
      formbt=true,
    )
    // Materializing $adapter first via $seed must not trick $fn into looking unique.
    poly_tuned.compile_entry(3, optimize=true) |> ignore
    let poly_fn = poly_tuned.compile_entry(4, optimize=true).functions[0]
    debug_inspect(
      (
        untuned_fn.traps.any(t => t.reason is IntegerDivisionByZero),
        promoted.imports.is_empty(),
        promoted.functions[0].traps.any(t => t.reason is IntegerDivisionByZero),
        poly_fn.traps.any(t => t.reason is IntegerDivisionByZero),
      ),
      content="(false, true, true, false)",
    )
  }
}

///|
test "formbt promotion discovers transitive call_ref targets inside inlined fresh closures" {
  let make_module = fn(polymorphic : Bool) -> @validator.ValidatedModule raise {
    let extra_decl = if polymorphic {
      "(elem declare func $closure_body $adapter $alt)"
    } else {
      "(elem declare func $closure_body)"
    }
    let extra_funcs = if polymorphic {
      (
        #| (func $alt (type $trait_fn) (param (ref struct) i32) (result i32)
        #|   local.get 1 i32.const 1 i32.sub)
        #| (func $seed (result (ref $trait_fn)) ref.func $adapter)
      )
    } else {
      ""
    }
    let source =
      #|(module
      #| (rec
      #|   (type $box (struct (field i32)))
      #|   (type $trait_fn (func (param (ref struct) i32) (result i32)))
      #|   (type $env (sub (struct (field (ref $closure_sig)))))
      #|   (type $closure (sub final $env (struct (field (ref $closure_sig)) (field (ref struct)) (field (ref $trait_fn)))))
      #|   (type $closure_sig (func (param (ref $env) i32) (result i32))))
      $| \{extra_decl}
      #| (func $inner (param (ref $box) i32) (result i32)
      #|   local.get 0 struct.get $box 0 local.get 1 i32.div_s)
      #| (func $adapter (type $trait_fn) (param (ref struct) i32) (result i32)
      #|   local.get 0 ref.cast (ref $box) local.get 1 call $inner)
      #| (func $closure_body (type $closure_sig) (param (ref $env) i32) (result i32)
      #|   (local $self (ref $closure))
      #|   local.get 0 ref.cast (ref $closure) local.tee $self
      #|   struct.get $closure 1
      #|   local.get 1
      #|   local.get $self struct.get $closure 2
      #|   call_ref $trait_fn)
      #| (func $apply (param (ref $env) i32) (result i32)
      #|   local.get 0 local.get 1 local.get 0 struct.get $env 0 call_ref $closure_sig)
      #| (func $caller (param (ref struct) (ref $trait_fn) i32) (result i32)
      #|   ref.func $closure_body local.get 0 local.get 1 struct.new $closure
      #|   local.get 2
      #|   call $apply)
      $| \{extra_funcs})
    @validator.ValidatedModule::new(@wat.parse(source))
  }
  let mono_mod = make_module(false)
  let poly_mod = make_module(true)
  for target in [@wasmoon_compiler.AArch64, X64] {
    let mono = @wasmoon_compiler.NovaCompiler::prepare(
      mono_mod,
      target,
      formbt=true,
    )
    let mono_caller = mono.compile_entry(4, optimize=true)
    let poly = @wasmoon_compiler.NovaCompiler::prepare(
      poly_mod,
      target,
      formbt=true,
    )
    // Materializing $adapter first via $seed must not cause $closure_body's
    // nested call_ref $trait_fn to treat $trait_fn as monomorphic.
    poly.compile_entry(6, optimize=true) |> ignore
    let poly_caller = poly.compile_entry(4, optimize=true)
    // Only the cold closure-guard fallback to $apply (3) remains as an import;
    // $adapter (1) and $inner (0) are completely inlined into the monomorphic hit arm.
    debug_inspect(
      (
        mono_caller.imports.map(i => i.function_index),
        mono_caller.functions[0].traps.any(t => {
          t.reason is IntegerDivisionByZero
        }),
        poly_caller.functions[0].traps.any(t => {
          t.reason is IntegerDivisionByZero
        }),
      ),
      content="([3], true, false)",
    )
  }
}
