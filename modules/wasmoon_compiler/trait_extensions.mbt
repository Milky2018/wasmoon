///|
pub extend JitPipelineDiagnostics with Debug::{to_repr}

///|
pub extend JitPipelineError with Debug::{to_repr}

///|
pub extend JitPipelineError with Show::{to_string, output}

///|
pub extend NativeTarget with Debug::{to_repr}

///|
pub extend NativeTarget with Eq::{not_equal, equal}
