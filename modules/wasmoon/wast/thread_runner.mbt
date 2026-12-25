///|
priv enum ThreadCall {
  Interpreter(@executor.SuspensionReason, @executor.ExecutionContinuation)
  Native(@wasmoon_jit.NativeSuspensionReason, @core_jit.JITCoreContinuation)
}

///|
fn ThreadCall::cancel(self : ThreadCall) -> Unit {
  match self {
    Interpreter(_, continuation) => continuation.cancel()
    Native(_, continuation) => continuation.cancel()
  }
}

///|
fn ThreadCall::waiting(self : ThreadCall) -> Bool {
  self is Interpreter(AtomicWait, _) || self is Native(AtomicWait, _)
}

///|
priv enum ThreadCallResult {
  Completed(Result[Array[@types.Value], WastRunnerError])
  Parked(ThreadCall)
}

///|
fn interpreter_thread_result(
  outcome : @executor.ResumableCallOutcome,
) -> ThreadCallResult {
  match outcome {
    Returned(values) => Completed(Ok(values))
    Suspended(GuestEffect(_), continuation) => {
      continuation.cancel()
      Completed(Err(GuestSuspension))
    }
    Suspended(HostCall(_), continuation) => {
      continuation.cancel()
      Completed(
        Err(RuntimeError("WAST thread has no asynchronous host driver")),
      )
    }
    Suspended(reason, continuation) => Parked(Interpreter(reason, continuation))
  }
}

///|
fn native_thread_result(
  outcome : @core_jit.JITCoreCallOutcome,
) -> ThreadCallResult {
  match outcome {
    NativeCoreReturned(values) => Completed(Ok(values))
    Thrown(exception) => {
      exception.close()
      Completed(Err(classify_jit_failure(UncaughtException)))
    }
    NativeCoreSuspended(HostCall, continuation) => {
      continuation.cancel()
      Completed(
        Err(RuntimeError("WAST thread has no asynchronous host driver")),
      )
    }
    NativeCoreSuspended(reason, continuation) =>
      Parked(Native(reason, continuation))
  }
}

///|
fn start_thread_call(
  ctx : WastContext,
  instance : @runtime.ModuleInstance,
  jit : @core_jit.JITModuleContext?,
  index : Int32,
  args : Array[@types.Value],
) -> ThreadCallResult {
  let (instance, jit, index) = resolve_wast_call(ctx, instance, jit, index) catch {
    error => return Completed(Err(error))
  }
  match jit {
    Some(jit) => {
      let outcome = jit.call_core_func_resumable(
        ctx.store,
        instance,
        index,
        args,
      ) catch {
        error => return Completed(Err(classify_jit_failure(error)))
      }
      native_thread_result(outcome)
    }
    None => {
      let outcome = @executor.call_func_by_index_resumable(
        ctx.store,
        instance,
        index,
        args,
        _ => None,
        cooperative=true,
      ) catch {
        error => return Completed(Err(classify_runtime_failure(error)))
      }
      interpreter_thread_result(outcome)
    }
  }
}

///|
fn ThreadCall::advance(self : ThreadCall) -> ThreadCallResult {
  match self {
    Interpreter(_, continuation) => {
      let outcome = continuation.continue_execution() catch {
        error => return Completed(Err(classify_runtime_failure(error)))
      }
      interpreter_thread_result(outcome)
    }
    Native(_, continuation) => {
      let outcome = continuation.continue_execution() catch {
        error => return Completed(Err(classify_jit_failure(error)))
      }
      native_thread_result(outcome)
    }
  }
}

///|
priv enum ThreadCompletion {
  Action(@wat.WastCommand, @wat.WastAction, Int32)
  Module(PreparedWastModule, Int32)
  ModuleTrap(String, Int32)
}

///|
priv struct WastThread {
  ctx : WastContext
  commands : Array[(@wat.WastCommand, Int32)]
  children : Map[String, Int32]
  child_scopes : Array[Int32]
  mut pc : Int32
  mut pending : (ThreadCompletion, ThreadCall)?
  mut joining : Int32?
  mut done : Bool
}

///|
fn WastThread::WastThread(
  ctx : WastContext,
  commands : Array[(@wat.WastCommand, Int32)],
) -> WastThread {
  {
    ctx,
    commands,
    children: Map([]),
    child_scopes: [],
    pc: 0,
    pending: None,
    joining: None,
    done: false,
  }
}

///|
fn WastThread::finish(
  self : WastThread,
  completion : ThreadCompletion,
  outcome : ThreadCallResult,
  result : WastResult,
  show_success : Bool,
) -> Unit {
  match outcome {
    Parked(call) => self.pending = Some((completion, call))
    Completed(values) => {
      self.pending = None
      match completion {
        Action(command, action, line) =>
          @core_wast.finish_action(
            self.ctx.modules,
            command,
            action,
            line,
            result,
            show_success,
            values,
          )
        Module(prepared, line) =>
          match values {
            Ok(_) => publish_wast_module(self.ctx, prepared)
            Err(error) =>
              result.record_failure(
                "line \{line}: module start failed: \{error}",
              )
          }
        ModuleTrap(expected, line) => {
          let matches = match values {
            Err(GuestTrap(message)) | Err(GuestExhaustion(message)) =>
              wast_trap_message_matches(message, expected)
            _ => false
          }
          if matches {
            result.record_pass()
            if show_success {
              println("line \{line}: assert_trap (module): PASSED")
            }
          } else {
            result.record_failure(
              "line \{line}: assert_trap (module): expected '\{expected}'",
            )
          }
        }
      }
    }
  }
}

///|
fn start_thread_action(
  ctx : WastContext,
  action : @wat.WastAction,
) -> ThreadCallResult {
  match action {
    Get(_, _) =>
      Completed(
        try invoke_action(ctx, action) catch {
          error => Err(error)
        } noraise {
          values => Ok(values)
        },
      )
    Invoke(name, function, arguments) => {
      let instance = ctx.modules.instance(name)
      guard instance is Some(instance) else {
        return Completed(
          Err(
            match name {
              Some(name) => ModuleNotFound(name)
              None => NoCurrentModule
            },
          ),
        )
      }
      let jit = ctx.jit_for_instance(instance)
      for export_ in instance.exports {
        if export_.name == function && export_.desc is Func(index) {
          let args = arguments.map(value => {
            wast_value_to_runtime(value, func_addrs=instance.func_addrs)
          }) catch {
            error => return Completed(Err(error))
          }
          return start_thread_call(ctx, instance, jit, index, args)
        }
      }
      Completed(Err(RuntimeError("unknown exported function: \{function}")))
    }
  }
}

///|
fn start_thread_validated_module(
  thread : WastThread,
  validated : @validator.ValidatedModule,
  name : String?,
  line : Int32,
  result : WastResult,
  show_success : Bool,
  trap~ : String? = None,
) -> Unit {
  let prepared = prepare_wast_module_or_raise(
    thread.ctx,
    validated,
    name,
    cooperative=true,
  ) catch {
    error => {
      if trap is Some(expected) {
        thread.finish(
          ModuleTrap(expected, line),
          Completed(Err(error)),
          result,
          show_success,
        )
      } else {
        result.record_failure(
          "line \{line}: module instantiation failed: \{error}",
        )
      }
      return
    }
  }
  let completion = match trap {
    Some(expected) => ModuleTrap(expected, line)
    None => Module(prepared, line)
  }
  let outcome = match validated.start() {
    Some(index) =>
      start_thread_call(thread.ctx, prepared.instance, prepared.jit, index, [])
    None => Completed(Ok([]))
  }
  thread.finish(completion, outcome, result, show_success)
}

///|
fn start_thread_module(
  thread : WastThread,
  module_ : @types.Module,
  name : String?,
  line : Int32,
  result : WastResult,
  show_success : Bool,
  trap~ : String? = None,
) -> Unit {
  let validated = thread.ctx.validate_module_for_wast(module_) catch {
    error => {
      let failure : WastRunnerError = RuntimeError(
        "module validation failed: \{error}",
      )
      if trap is Some(expected) {
        thread.finish(
          ModuleTrap(expected, line),
          Completed(Err(failure)),
          result,
          show_success,
        )
      } else {
        result.record_failure(
          "line \{line}: module instantiation failed: \{failure}",
        )
      }
      return
    }
  }
  start_thread_validated_module(
    thread,
    validated,
    name,
    line,
    result,
    show_success,
    trap~,
  )
}

///|
fn shared_thread_context(
  parent : WastContext,
  shared : String?,
) -> WastContext raise WastRunnerError {
  let child = WastContext(
    engine=parent.engine,
    formbt=parent.formbt,
    tier_budget=parent.tier_budget,
    features=parent.features,
    nan_canonicalization=parent.store.nan_canonicalization,
    register_named_modules=parent.register_named_modules,
    wasmtime_validation=parent.wasmtime_validation,
    stats=parent.stats,
    on_module_bound=parent.on_module_bound,
  ) catch {
    error => raise RuntimeError(error.to_string())
  }
  errdefer child.close()
  child.cooperative = parent.cooperative
  child.modules.inherit_definitions(parent.modules)
  if shared is Some(name) {
    guard parent.modules.instance(Some(name)) is Some(original) else {
      raise ModuleNotFound(name)
    }
    let memories : Array[Int32] = []
    let exports : Array[(String, @runtime.ExternVal)] = []
    let memory_indices : Map[Int32, Int32] = Map([])
    for export_ in original.exports {
      // Store-local functions, globals and tables cannot cross the boundary.
      // Only shared memories are store-independent import capabilities.
      if export_.desc is Memory(index) {
        let memory = parent.store.get_mem(original.mem_addrs[index]) catch {
          error => raise classify_runtime_failure(error)
        }
        if !memory.is_shared() {
          continue
        }
        let local_index = match memory_indices.get(index) {
          Some(index) => index
          None => {
            let index_in_child = memories.length()
            let address = child.store.alloc_shared_mem(memory) catch {
              error => raise classify_runtime_failure(error)
            }
            memories.push(address)
            memory_indices.set(index, index_in_child)
            index_in_child
          }
        }
        exports.push(
          (export_.name, @runtime.ExternVal::memory(memories[local_index])),
        )
      }
    }
    let instance = child.store.host_exports(exports) catch {
      error => raise classify_runtime_failure(error)
    }
    child.modules.register(name, instance)
  }
  child
}

///|
fn WastThread::step(
  self : WastThread,
  threads : Array[WastThread],
  result : WastResult,
  show_success : Bool,
) -> Unit {
  if self.done {
    return
  }
  if self.pending is Some((completion, call)) {
    self.pending = None
    self.finish(completion, call.advance(), result, show_success)
    return
  }
  if self.joining is Some(index) {
    if !threads[index].done {
      return
    }
    self.joining = None
  }
  if self.pc >= self.commands.length() {
    if self.child_scopes.all(index => threads[index].done) {
      self.done = true
      self.ctx.close()
    }
    return
  }
  let (command, line) = self.commands[self.pc]
  self.pc += 1
  match command {
    Thread(name, shared, commands) => {
      let context = shared_thread_context(self.ctx, shared) catch {
        error => {
          result.record_failure(
            "line \{line}: thread '\{name}' failed: \{error}",
          )
          return
        }
      }
      let index = threads.length()
      threads.push(WastThread(context, commands))
      self.children.set(name, index)
      self.child_scopes.push(index)
    }
    Wait(name) =>
      match self.children.get(name) {
        Some(index) => {
          self.children.remove(name)
          self.joining = Some(index)
        }
        None => result.record_failure("line \{line}: no thread named '\{name}'")
      }
    AssertReturn(action, _)
    | AssertTrap(action, _)
    | AssertSuspension(action, _)
    | AssertException(action)
    | AssertExhaustion(action, _)
    | Action(action) =>
      self.finish(
        Action(command, action, line),
        start_thread_action(self.ctx, action),
        result,
        show_success,
      )
    Module(module_, name) =>
      start_thread_module(self, module_, name, line, result, show_success)
    ModuleInstance(name, definition_name) => {
      let definition = self.ctx.modules.definition(definition_name)
      match definition {
        Some(validated) =>
          start_thread_validated_module(
            self, validated, name, line, result, show_success,
          )
        None =>
          result.record_failure("line \{line}: module definition not found")
      }
    }
    ModuleQuote(parts) => {
      let module_ = @wat.parse(parts.join(""), implicit_module=true) catch {
        error => {
          result.record_failure(
            "line \{line}: quoted module parse failed: \{error}",
          )
          return
        }
      }
      start_thread_module(self, module_, None, line, result, show_success)
    }
    AssertModuleTrap(source, expected) => {
      let module_ = @core_wast.parse_module_source(source) catch {
        error => {
          result.record_failure(
            "line \{line}: module parse failed before instantiation: \{error}",
          )
          return
        }
      }
      start_thread_module(
        self,
        module_,
        None,
        line,
        result,
        show_success,
        trap=Some(expected),
      )
    }
    _ => run_wast_command(self.ctx, command, line, result, show_success)
  }
}

///|
fn run_threaded_wast(
  ctx : WastContext,
  script : @wat.WastScript,
  result : WastResult,
  show_success : Bool,
) -> Unit {
  ctx.cooperative = true
  let threads = [WastThread(ctx, script.commands)]
  defer {
    // First remove every parked invocation, then release any owning Store.
    for thread in threads {
      if thread.pending is Some((_, call)) {
        call.cancel()
        thread.pending = None
      }
    }
    for thread in threads {
      thread.ctx.close()
    }
  }
  while !threads[0].done {
    let count = threads.length()
    let mut runnable = false
    for index in 0..<count {
      let thread = threads[index]
      if thread.done {
        continue
      }
      if thread.pending is Some((_, call)) {
        if !call.waiting() {
          runnable = true
        }
      } else if thread.joining is None && thread.pc < thread.commands.length() {
        runnable = true
      }
      thread.step(threads, result, show_success)
    }
    if !runnable && !threads[0].done {
      @wasmoon_jit.cooperative_idle()
    }
  }
}
