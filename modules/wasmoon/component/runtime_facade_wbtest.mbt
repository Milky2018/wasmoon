///|
fn component_runtime_async_import_fixture() -> Bytes raise @component_text.ComponentTextError {
  @component_text.parse_component_wat(
    (
      #|(component
      #|  (import "host"
      #|    (instance $host
      #|      (export "wait" (func async (result u32)))))
      #|  (alias export $host "wait" (func $wait))
      #|  (export "wait" (func $wait)))
      #|
    ),
  )
}

///|
fn component_runtime_async_host(
  ready : Ref[Bool],
  cancellations : Ref[Int32],
) -> ComponentHostInstaller {
  ComponentHostInstaller::from_linker_installer(fn(
    linker,
  ) raise @runtime_impl.ComponentRuntimeError {
    let host_runtime = linker.host_runtime_state()
    let builder = linker.host_instance_builder("host", host_runtime)
    builder.add_async_func(
      "wait",
      { is_async: true, params: [], result: Some(Prim(U32)), },
      fn(_args, _table) {
        HostFuture(
          fn() { if ready.val { Ready([U32(17)]) } else { Pending } },
          fn() { cancellations.val = cancellations.val + 1 },
        )
      },
    )
    linker.add_import("host", Instance(builder.finish()))
  })
}

///|
async test "component async join and runtime close share one call lifecycle" {
  let ready = Ref(false)
  let cancellations = Ref(0)
  let runtime = ComponentRuntime(engine=interpreter_component_engine())
  runtime.install(component_runtime_async_host(ready, cancellations))
  let function = runtime
    .instantiate("async-host", component_runtime_async_import_fixture())
    .bind("wait")
  let joined = function.start([])
  let progress = []
  let mut result = []
  @async.with_task_group(group => {
    let task = group.spawn(no_wait=true, () => joined.join())
    group.spawn_bg() <| () => {
      progress.push("other process ran")
      ready.val = true
    }
    result = task.wait()
  })
  ready.val = false
  let cancelled = function.start([])
  debug_inspect(cancelled.poll(), content="Pending")
  runtime.close()
  let cancelled_error = try cancelled.poll() catch {
    error => error
  } noraise {
    _ => fail("expected runtime close to cancel the call")
  }
  debug_inspect(
    (result, progress, cancellations.val, cancelled_error),
    content=(
      #|([U32(17)], ["other process ran"], 1, Cancelled)
    ),
  )
}

///|
test "component invocation keeps the guest trap kind when the function name contains unreachable" {
  let bytes = @component_text.parse_component_wat(
    (
      #|(component
      #|  (core module $m
      #|    (func $unreachable-helper (export "unreachable-helper") (result i32)
      #|      i32.const 1 i32.const 0 i32.div_s))
      #|  (core instance $i (instantiate $m))
      #|  (func (export "check") (result s32)
      #|    (canon lift (core func $i "unreachable-helper"))))
    ),
  )
  let runtime = ComponentRuntime(engine=native_component_engine())
  defer runtime.close()
  let function = runtime.instantiate("trap-test", bytes).bind("check")
  try function.call([]) catch {
    InvocationFailed(message) =>
      assert_true(message.contains("integer divide by zero"), msg=message)
    error => fail(error.to_string())
  } noraise {
    _ => fail("expected a guest trap")
  }
}

///|
test "prepared command validates before host setup and observes runtime close" {
  let runtime = ComponentRuntime(engine=interpreter_component_engine())
  try runtime.prepare_instantiation("command", b"bad") catch {
    ParseFailed(_) => ()
    error => fail(error.to_string())
  } noraise {
    _ => fail("malformed component reached host setup")
  }
  let instantiate = runtime.prepare_instantiation(
    "command",
    component_runtime_async_import_fixture(),
  )
  runtime.install(component_runtime_async_host(Ref(true), Ref(0)))
  let instance = instantiate()
  instance.bind("wait") |> ignore
  runtime.close()
  try instantiate() catch {
    RuntimeClosed => ()
    error => fail(error.to_string())
  } noraise {
    _ => fail("prepared instantiation reused a closed runtime")
  }
}
