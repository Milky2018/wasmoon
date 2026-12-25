///|
fn component_execution_engine(
  engine~ : @core_jit.Engine,
  formbt~ : Bool,
  on_execution : ((@component_runtime.NativeComponentExecutionEvent) -> Unit)?,
) -> @component_runtime.ComponentEngine {
  @component_runtime.component_engine(
    engine,
    formbt~,
    on_execution=on_execution.unwrap_or(fn(_event) { () }),
  )
}
