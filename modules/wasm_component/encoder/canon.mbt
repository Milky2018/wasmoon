///|
/// Binary encoders for Component Model canonical ABI options and definitions.

///|
fn write_canon_opt(out : @binary.Writer, opt : @model.CanonOpt) -> Unit {
  match opt {
    StringEncoding(Utf8) => out.write_byte(@model.CANON_OPT_UTF8)
    StringEncoding(Utf16) => out.write_byte(@model.CANON_OPT_UTF16)
    StringEncoding(Latin1Utf16) => out.write_byte(@model.CANON_OPT_LATIN1_UTF16)
    Memory(idx) => {
      out.write_byte(@model.CANON_OPT_MEMORY)
      out.write_u32(idx)
    }
    Realloc(idx) => {
      out.write_byte(@model.CANON_OPT_REALLOC)
      out.write_u32(idx)
    }
    PostReturn(idx) => {
      out.write_byte(@model.CANON_OPT_POST_RETURN)
      out.write_u32(idx)
    }
    Async => out.write_byte(@model.CANON_OPT_ASYNC)
    Callback(idx) => {
      out.write_byte(@model.CANON_OPT_CALLBACK)
      out.write_u32(idx)
    }
    CoreType(idx) => {
      out.write_byte(@model.CANON_OPT_CORE_TYPE)
      out.write_u32(idx)
    }
    Gc => out.write_byte(@model.CANON_OPT_GC)
  }
}

///|
fn write_canon_opts(
  out : @binary.Writer,
  opts : ArrayView[@model.CanonOpt],
) -> Unit {
  out.write_u32(opts.length())
  for opt in opts {
    write_canon_opt(out, opt)
  }
}

///|
fn write_canon_bool(out : @binary.Writer, flag : Bool) -> Unit {
  out.write_byte(if flag { 0x01 } else { 0x00 })
}

///|
fn core_valtype_opcode_for_context(vt : @types.ValueType) -> Int32 {
  match vt {
    I32 => @model.CORE_VALTYPE_I32
    I64 => @model.CORE_VALTYPE_I64
    F32 => @model.CORE_VALTYPE_F32
    F64 => @model.CORE_VALTYPE_F64
    V128 => @model.CORE_VALTYPE_V128
    FuncRef => @model.CORE_VALTYPE_FUNCREF
    ExternRef => @model.CORE_VALTYPE_EXTERNREF
    _ => @model.CORE_VALTYPE_I32
  }
}

///|
fn write_canon(out : @binary.Writer, canon : @model.Canon) -> Unit {
  match canon {
    Lift(core_func, opts, ft) => {
      out.write_byte(@model.CANON_LIFT)
      out.write_byte(@model.CORE_SORT_FUNC)
      out.write_u32(core_func)
      write_canon_opts(out, opts)
      out.write_u32(ft)
    }
    Lower(func, opts) => {
      out.write_byte(@model.CANON_LOWER)
      out.write_byte(@model.CORE_SORT_FUNC)
      out.write_u32(func)
      write_canon_opts(out, opts)
    }
    ResourceNew(ty) => {
      out.write_byte(@model.CANON_RESOURCE_NEW)
      out.write_u32(ty)
    }
    ResourceDrop(ty) => {
      out.write_byte(@model.CANON_RESOURCE_DROP)
      out.write_u32(ty)
    }
    ResourceRep(ty) => {
      out.write_byte(@model.CANON_RESOURCE_REP)
      out.write_u32(ty)
    }
    TaskCancel => out.write_byte(@model.CANON_TASK_CANCEL)
    SubtaskCancel(is_async) => {
      out.write_byte(@model.CANON_SUBTASK_CANCEL)
      write_canon_bool(out, is_async)
    }
    TaskReturn(result, opts) => {
      out.write_byte(@model.CANON_TASK_RETURN)
      write_resultlist(out, result)
      write_canon_opts(out, opts)
    }
    ContextGet(vt, idx) => {
      out.write_byte(@model.CANON_CONTEXT_GET)
      out.write_byte(core_valtype_opcode_for_context(vt))
      out.write_u32(idx)
    }
    ContextSet(vt, idx) => {
      out.write_byte(@model.CANON_CONTEXT_SET)
      out.write_byte(core_valtype_opcode_for_context(vt))
      out.write_u32(idx)
    }
    ThreadYield(cancellable) => {
      out.write_byte(@model.CANON_THREAD_YIELD)
      write_canon_bool(out, cancellable)
    }
    SubtaskDrop => out.write_byte(@model.CANON_SUBTASK_DROP)
    StreamNew(ty) => {
      out.write_byte(@model.CANON_STREAM_NEW)
      out.write_u32(ty)
    }
    StreamRead(ty, opts) => {
      out.write_byte(@model.CANON_STREAM_READ)
      out.write_u32(ty)
      write_canon_opts(out, opts)
    }
    StreamWrite(ty, opts) => {
      out.write_byte(@model.CANON_STREAM_WRITE)
      out.write_u32(ty)
      write_canon_opts(out, opts)
    }
    StreamCancelRead(ty, is_async) => {
      out.write_byte(@model.CANON_STREAM_CANCEL_READ)
      out.write_u32(ty)
      write_canon_bool(out, is_async)
    }
    StreamCancelWrite(ty, is_async) => {
      out.write_byte(@model.CANON_STREAM_CANCEL_WRITE)
      out.write_u32(ty)
      write_canon_bool(out, is_async)
    }
    StreamDropReadable(ty) => {
      out.write_byte(@model.CANON_STREAM_DROP_READABLE)
      out.write_u32(ty)
    }
    StreamDropWritable(ty) => {
      out.write_byte(@model.CANON_STREAM_DROP_WRITABLE)
      out.write_u32(ty)
    }
    FutureNew(ty) => {
      out.write_byte(@model.CANON_FUTURE_NEW)
      out.write_u32(ty)
    }
    FutureRead(ty, opts) => {
      out.write_byte(@model.CANON_FUTURE_READ)
      out.write_u32(ty)
      write_canon_opts(out, opts)
    }
    FutureWrite(ty, opts) => {
      out.write_byte(@model.CANON_FUTURE_WRITE)
      out.write_u32(ty)
      write_canon_opts(out, opts)
    }
    FutureCancelRead(ty, is_async) => {
      out.write_byte(@model.CANON_FUTURE_CANCEL_READ)
      out.write_u32(ty)
      write_canon_bool(out, is_async)
    }
    FutureCancelWrite(ty, is_async) => {
      out.write_byte(@model.CANON_FUTURE_CANCEL_WRITE)
      out.write_u32(ty)
      write_canon_bool(out, is_async)
    }
    FutureDropReadable(ty) => {
      out.write_byte(@model.CANON_FUTURE_DROP_READABLE)
      out.write_u32(ty)
    }
    FutureDropWritable(ty) => {
      out.write_byte(@model.CANON_FUTURE_DROP_WRITABLE)
      out.write_u32(ty)
    }
    ErrorContextNew(opts) => {
      out.write_byte(@model.CANON_ERROR_CONTEXT_NEW)
      write_canon_opts(out, opts)
    }
    ErrorContextDebugMessage(opts) => {
      out.write_byte(@model.CANON_ERROR_CONTEXT_DEBUG_MESSAGE)
      write_canon_opts(out, opts)
    }
    ErrorContextDrop => out.write_byte(@model.CANON_ERROR_CONTEXT_DROP)
    WaitableSetNew => out.write_byte(@model.CANON_WAITABLE_SET_NEW)
    WaitableSetWait(cancellable, mem) => {
      out.write_byte(@model.CANON_WAITABLE_SET_WAIT)
      write_canon_bool(out, cancellable)
      out.write_u32(mem)
    }
    WaitableSetPoll(cancellable, mem) => {
      out.write_byte(@model.CANON_WAITABLE_SET_POLL)
      write_canon_bool(out, cancellable)
      out.write_u32(mem)
    }
    WaitableSetDrop => out.write_byte(@model.CANON_WAITABLE_SET_DROP)
    WaitableJoin => out.write_byte(@model.CANON_WAITABLE_JOIN)
    BackpressureInc => out.write_byte(@model.CANON_BACKPRESSURE_INC)
    BackpressureDec => out.write_byte(@model.CANON_BACKPRESSURE_DEC)
    ThreadIndex => out.write_byte(@model.CANON_THREAD_INDEX)
    ThreadNewIndirect(ty, table) => {
      out.write_byte(@model.CANON_THREAD_NEW_INDIRECT)
      out.write_u32(ty)
      out.write_u32(table)
    }
    ThreadResumeLater => out.write_byte(@model.CANON_THREAD_RESUME_LATER)
    ThreadSuspend(cancellable) => {
      out.write_byte(@model.CANON_THREAD_SUSPEND)
      write_canon_bool(out, cancellable)
    }
    ThreadSuspendThenResume(cancellable) => {
      out.write_byte(@model.CANON_THREAD_SUSPEND_THEN_RESUME)
      write_canon_bool(out, cancellable)
    }
    ThreadYieldThenResume(cancellable) => {
      out.write_byte(@model.CANON_THREAD_YIELD_THEN_RESUME)
      write_canon_bool(out, cancellable)
    }
    ThreadSuspendThenPromote(cancellable) => {
      out.write_byte(@model.CANON_THREAD_SUSPEND_THEN_PROMOTE)
      write_canon_bool(out, cancellable)
    }
    ThreadYieldThenPromote(cancellable) => {
      out.write_byte(@model.CANON_THREAD_YIELD_THEN_PROMOTE)
      write_canon_bool(out, cancellable)
    }
  }
}
