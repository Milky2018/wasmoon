///|
pub using @ffi {
  type ExecCodeHandle,
  type CodeFile,
  alloc_exec_managed,
  stage_exec_managed,
  finalize_exec_managed,
  release_exec_managed,
  exec_code_pointer,
}
