///|
test "WAST native engines resolve mismatched $id exports, multi-export aliases, and re-exports without interpreter fallback" {
  let source =
    #|(module $provider
    #|  (func $private_helper (result i32) i32.const 7)
    #|  (func $internal_id (export "public_api") (result i32)
    #|    (i32.add (call $private_helper) (i32.const 35)))
    #|  (func $multi (export "alias_a") (export "alias_b") (param i32) (result i32)
    #|    (i32.mul (local.get 0) (i32.const 3))))
    #|(register "provider" $provider)
    #|(module
    #|  (import "provider" "public_api" (func $imported_api (result i32)))
    #|  (export "reexported_api" (func $imported_api)))
    #|(assert_return (invoke $provider "public_api") (i32.const 42))
    #|(assert_return (invoke $provider "alias_a" (i32.const 6)) (i32.const 18))
    #|(assert_return (invoke $provider "alias_b" (i32.const 9)) (i32.const 27))
    #|(assert_return (invoke "reexported_api") (i32.const 42))
  let script = parse(source)
  for engine in [@core_jit.Interp, Nova, Tiered, Eager] {
    let bound : Array[@core_jit.JITModuleContext] = []
    let stats = WastNativeStats::new()
    let ctx = WastContext(
      engine~,
      stats~,
      on_module_bound=Some((jit, _) => bound.push(jit)),
    )
    defer ctx.close()
    let result = WastResult()
    for (cmd, line) in script.commands {
      run_wast_command(ctx, cmd, line, result, false)
    }
    inspect(result.failures.join("; "), content="")
    inspect(result.failed, content="0")
    inspect(result.passed, content="4")
    if engine.is_native() {
      inspect(stats.compiled_modules, content="2")
    }
    if engine is (Nova | Tiered) {
      // Provider defines 3 local functions ($private_helper, $internal_id, $multi);
      // all 3 must have been compiled and executed by Nova rather than @executor.
      inspect(bound[0].jit_module.nova_counts().0, content="3")
    }
    // Unexported internal WAT $id names must never be callable via (invoke ...).
    let unexported_result = WastResult()
    for
      entry in parse(
        "(assert_return (invoke $provider \"internal_id\") (i32.const 42))",
      ).commands {
      run_wast_command(ctx, entry.0, entry.1, unexported_result, false)
    }
    inspect(unexported_result.passed, content="0")
    inspect(unexported_result.failed, content="1")
    inspect(
      unexported_result.failures[0].contains(
        "unknown exported function: internal_id",
      ),
      content="true",
    )
  }
}

///|
test "WAST assert_trap module executes start natively, preserves prior imported table writes, and rejects host errors in start" {
  let source =
    #|(module $host_table
    #|  (table (export "tab") 1 funcref))
    #|(register "host_table" $host_table)
    #|(assert_trap
    #|  (module
    #|    (import "host_table" "tab" (table 1 funcref))
    #|    (func $escaped (result i32) i32.const 91)
    #|    (elem (i32.const 0) $escaped)
    #|    (func $boom unreachable)
    #|    (start $boom))
    #|  "unreachable")
    #|(module
    #|  (type $sig (func (result i32)))
    #|  (import "host_table" "tab" (table 1 funcref))
    #|  (func (export "call_escaped") (result i32)
    #|    (call_indirect (type $sig) (i32.const 0))))
    #|(assert_return (invoke "call_escaped") (i32.const 91))
  let script = parse(source)
  for engine in [@core_jit.Interp, Nova, Tiered, Eager] {
    let bound : Array[@core_jit.JITModuleContext] = []
    let ctx = WastContext(
      engine~,
      on_module_bound=Some((jit, _) => bound.push(jit)),
    )
    defer ctx.close()
    let linker = @runtime.Linker::with_store(ctx.store)
    linker.add_host_func("host", "trap", fn(_args) raise @runtime.RuntimeError {
      raise Unreachable
    })
    ctx.modules.register("host", linker.get_module("host").unwrap())
    let result = WastResult()
    for (cmd, line) in script.commands {
      run_wast_command(ctx, cmd, line, result, false)
    }
    inspect(result.failures.join("; "), content="")
    inspect(result.failed, content="0")
    inspect(result.passed, content="2")
    if engine is (Nova | Tiered) {
      // Bound module 1 is the trapping module: both $boom (in start) and
      // $escaped (via later indirect call) must have executed in Nova.
      inspect(bound[1].jit_module.nova_counts().0, content="2")
    }
    // Host errors raised during `start` (both direct host start and guest wrapper)
    // must be classified as host RuntimeErrors, never accepted by `assert_trap`.
    let host_start_script = parse(
      (
        #|(assert_trap (module (import "host" "trap" (func $h)) (start $h)) "unreachable")
        #|(assert_trap (module (import "host" "trap" (func $h)) (func $s (call $h)) (start $s)) "unreachable")
      ),
    )
    let host_start_result = WastResult()
    for (cmd, line) in host_start_script.commands {
      run_wast_command(ctx, cmd, line, host_start_result, false)
    }
    inspect(host_start_result.passed, content="0")
    inspect(host_start_result.failed, content="2")
  }
}
