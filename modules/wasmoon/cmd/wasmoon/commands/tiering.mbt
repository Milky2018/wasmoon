///|
priv struct TierInput {
  owner : @runtime.ModuleInstance
  module_ : @types.Module
  compiler : @compiler.TierCompiler
  actual_memory_max : Int32?
}

///|
/// The CLI owns the execution session and closes its installed images in
/// reverse publication order after the last guest call has returned.
fn new_tiering(
  store : @runtime.Store,
  contexts : Array[@core_jit.JITModuleContext],
  opt_level : Int32,
  formbt : Bool,
) -> @executor.Tiering {
  let inputs : Map[Int32, TierInput] = Map([])
  Tiering(store, fn(
    tier,
    instance,
    validated,
    index,
  ) raise @runtime.RuntimeError {
    let key = instance.store_index()
    let input = match inputs.get(key) {
      Some(input) if physical_equal(input.owner, instance) => input
      _ => {
        let prepared = match
          prepare_native_module(
            validated.snapshot(),
            instance,
            store,
            Some(validated),
            validated.features(),
            None,
          ) {
          Ok(input) => input
          Err(message) => raise InvalidModule(message)
        }
        let input = TierInput::{
          owner: instance,
          module_: prepared.lowered,
          compiler: TierCompiler(prepared.validated),
          actual_memory_max: prepared.actual_memory_max,
        }
        inputs[key] = input
        input
      }
    }
    let artifact = input.compiler.compile_hot_function(
      index,
      opt_level~,
      actual_memory_max=input.actual_memory_max,
      formbt~,
      nan_canonicalization=store.nan_canonicalization,
    ) catch {
      error =>
        raise LinkErrorDetail("tier compilation of function \{index}: \{error}")
    }
    let loaded = verify_compiled_jit_artifact(artifact) catch {
      error => raise LinkErrorDetail("tier verification: \{Repr(error)}")
    }
    let ctx = match
      bind_native_module_context(
        input.module_,
        instance,
        store,
        loaded,
        _ => (),
        _ => false,
        tiering=Some(tier),
      ) {
      Ok(context) => context
      Err(message) => raise LinkErrorDetail(message)
    }
    contexts.push(ctx)
    @logger.debug(
      "tiered: promoted function \{index} of instance \{instance.store_index()}",
    )
    TierEntry(fn(args) raise @runtime.RuntimeError {
      let result = ctx.call_core_func_with_exception(
        store, instance, index, args,
      ) catch {
        Exit(status) => raise HostExit(status)
        HostInvocation(error) => return HostFailed(error)
        Trap(kind, message) => raise tier_trap(kind, message)
        Cancelled => raise ExecutionCancelled
        UncaughtException => raise UncaughtException
        error => raise LinkErrorDetail(error.to_string())
      }
      match result {
        Returned(values) => Returned(values)
        Thrown(exception) => {
          defer exception.close()
          guard store.borrow_rooted_value(exception) is ExnRef(address) else {
            raise TypeMismatch
          }
          let exn = store.get_exn(address)
          Thrown(exn.tag_addr, exn.values)
        }
      }
    })
  })
}

///|
fn tier_trap(
  kind : @wasmoon_jit.JITTrapKind,
  message : String,
) -> @runtime.RuntimeError {
  match kind {
    MemoryOutOfBounds => OutOfBoundsMemoryAccess
    StackExhaustion => CallStackExhausted
    Unreachable => Unreachable
    IndirectCallTypeMismatch => IndirectCallTypeMismatch
    InvalidConversionToInteger => InvalidConversion
    IntegerDivisionByZero => DivisionByZero
    IntegerOverflow => IntegerOverflow
    OutOfMemory => OutOfMemory
    InvocationCancelled => ExecutionCancelled
    UncaughtException => UncaughtException
    TableOutOfBounds => OutOfBoundsTableAccess
    NullReference => NullReference
    UnalignedAtomic => UnalignedAtomic
    CastFailure => CastFailure
    ArrayOutOfBounds => OutOfBoundsArrayAccess
    UninitializedElement => UninitializedElement
    UndefinedElement => UndefinedElement
    AllocationSizeTooLarge => AllocationTooLarge
    AtomicWaitNonSharedMemory => AtomicWaitNonSharedMemory
    AllocationFailed => TableAllocationFailed
    ContinuationConsumed => ContinuationAlreadyConsumed
    UnhandledSuspension => UnhandledSuspension
    _ => LinkErrorDetail(message)
  }
}
