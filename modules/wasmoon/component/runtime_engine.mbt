///|
/// Reusable component execution policy.
///
/// This stable wrapper intentionally hides the Store-scoped core execution
/// engine owned by the implementation adapter.
struct ComponentEngine {
  open_session : () -> @runtime_impl.CoreExecutionEngine
}

///|
#derive(Debug, Eq)
pub(all) enum NativeComponentExecutionEvent {
  RunToReturn
  Resumable
  ExplicitInterpreter
}

///|
pub fn interpreter_component_engine() -> ComponentEngine {
  { open_session: fn() { @runtime_impl.interpreter_core_execution_engine() }, }
}

///|
/// Select the component core execution engine matching a unified `@core_jit.Engine`.
pub fn component_engine(
  engine : @core_jit.Engine,
  tier_budget~ : Int32 = @core_jit.DEFAULT_TIERED_BUDGET,
  formbt~ : Bool = false,
  on_execution~ : (NativeComponentExecutionEvent) -> Unit = fn(_event) { () },
) -> ComponentEngine {
  if !engine.is_native() {
    interpreter_component_engine()
  } else {
    native_component_engine(
      core_engine=engine,
      tier_budget~,
      formbt~,
      on_execution~,
    )
  }
}

///|
pub fn native_component_engine(
  core_engine~ : @core_jit.Engine = Eager,
  tier_budget~ : Int32 = @core_jit.DEFAULT_TIERED_BUDGET,
  formbt~ : Bool = false,
  on_execution~ : (NativeComponentExecutionEvent) -> Unit = fn(_event) { () },
) -> ComponentEngine {
  if !core_engine.is_native() {
    return interpreter_component_engine()
  }
  {
    open_session: fn() {
      @component_native.open_native_component_session(
        engine=core_engine,
        tier_budget~,
        formbt=core_engine is (Eager | Tiered) && formbt,
        on_execution=fn(event) {
          on_execution(
            match event {
              RunToReturn => RunToReturn
              Resumable => Resumable
              ExplicitInterpreter => ExplicitInterpreter
            },
          )
        },
      )
    },
  }
}

///|
fn ComponentEngine::open_session(
  self : ComponentEngine,
) -> @runtime_impl.CoreExecutionEngine {
  (self.open_session)()
}
