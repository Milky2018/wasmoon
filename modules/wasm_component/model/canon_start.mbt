///|
/// Parsing for canonical section (8) and start section (9).

///|
#derive(Debug, Eq)
pub(all) enum StringEncoding {
  Utf8
  Utf16
  Latin1Utf16
}

///|
#derive(Debug, Eq)
pub(all) enum CanonOpt {
  StringEncoding(StringEncoding)
  Memory(Int32)
  Realloc(Int32)
  PostReturn(Int32)
  CoreType(Int32)
  Gc
  Async
  Callback(Int32)
}

///|
#derive(Debug, Eq)
pub(all) enum Canon {
  Lift(Int32, Array[CanonOpt], Int32) // core funcidx, opts, typeidx
  Lower(Int32, Array[CanonOpt]) // funcidx, opts
  BackpressureInc
  BackpressureDec
  ContextGet(@types.ValueType, Int32) // valtype, context index
  ContextSet(@types.ValueType, Int32) // valtype, context index
  TaskReturn(ValType?, Array[CanonOpt]) // result, opts
  TaskCancel
  ThreadIndex
  ThreadYield(Bool) // cancellable?
  ThreadSuspendThenResume(Bool) // cancellable?
  ThreadYieldThenResume(Bool) // cancellable?
  ThreadSuspendThenPromote(Bool) // cancellable?
  ThreadYieldThenPromote(Bool) // cancellable?
  ThreadResumeLater
  ThreadSuspend(Bool) // cancellable?
  ThreadNewIndirect(Int32, Int32) // core functype index, core table index
  WaitableSetNew
  WaitableSetWait(Bool, Int32) // cancellable?, core memidx
  WaitableSetPoll(Bool, Int32) // cancellable?, core memidx
  WaitableSetDrop
  WaitableJoin
  SubtaskCancel(Bool)
  SubtaskDrop
  StreamNew(Int32) // stream typeidx
  StreamRead(Int32, Array[CanonOpt]) // stream typeidx, opts
  StreamWrite(Int32, Array[CanonOpt]) // stream typeidx, opts
  StreamCancelRead(Int32, Bool) // stream typeidx, async?
  StreamCancelWrite(Int32, Bool) // stream typeidx, async?
  StreamDropReadable(Int32) // stream typeidx
  StreamDropWritable(Int32) // stream typeidx
  FutureNew(Int32) // future typeidx
  FutureRead(Int32, Array[CanonOpt]) // future typeidx, opts
  FutureWrite(Int32, Array[CanonOpt]) // future typeidx, opts
  FutureCancelRead(Int32, Bool) // future typeidx, async?
  FutureCancelWrite(Int32, Bool) // future typeidx, async?
  FutureDropReadable(Int32) // future typeidx
  FutureDropWritable(Int32) // future typeidx
  ErrorContextNew(Array[CanonOpt]) // opts
  ErrorContextDebugMessage(Array[CanonOpt]) // opts
  ErrorContextDrop
  ResourceNew(Int32) // typeidx
  ResourceDrop(Int32) // typeidx
  ResourceRep(Int32) // typeidx
}

///|
pub impl Show for Canon with fn output(self, logger) {
  logger.write_string(@types.compact_show_repr(Repr(self).to_string()))
}

///|
fn parse_context_core_valtype(
  reader : Reader,
) -> @types.ValueType raise ComponentParseError {
  let b = reader.read_u8()
  match b {
    CORE_VALTYPE_I32 => I32
    CORE_VALTYPE_I64 => I64
    _ => raise InvalidCanonSection
  }
}

///|
fn parse_canon_resultlist(
  reader : Reader,
) -> ValType? raise ComponentParseError {
  match reader.read_u8() {
    RESULTLIST_SINGLE =>
      Some(parse_valtype(reader, invalid=InvalidCanonSection))
    RESULTLIST_EMPTY => {
      if reader.read_u8() != 0x00 {
        raise InvalidCanonSection
      }
      None
    }
    _ => raise InvalidCanonSection
  }
}

///|
fn parse_canon_bool_flag(reader : Reader) -> Bool raise ComponentParseError {
  match reader.read_u8() {
    0x00 => false
    0x01 => true
    _ => raise InvalidCanonSection
  }
}

///|
fn parse_opts(reader : Reader) -> Array[CanonOpt] raise ComponentParseError {
  reader.read_vector(reader => {
    match reader.read_u8() {
      CANON_OPT_UTF8 => StringEncoding(Utf8)
      CANON_OPT_UTF16 => StringEncoding(Utf16)
      CANON_OPT_LATIN1_UTF16 => StringEncoding(Latin1Utf16)
      CANON_OPT_MEMORY => Memory(reader.read_leb_u32())
      CANON_OPT_REALLOC => Realloc(reader.read_leb_u32())
      CANON_OPT_POST_RETURN => PostReturn(reader.read_leb_u32())
      CANON_OPT_CORE_TYPE => CoreType(reader.read_leb_u32())
      CANON_OPT_GC => Gc
      CANON_OPT_ASYNC => Async
      CANON_OPT_CALLBACK => Callback(reader.read_leb_u32())
      _ => raise InvalidCanonSection
    }
  })
}

///|
fn parse_canon(reader : Reader) -> Canon raise ComponentParseError {
  let tag = reader.read_u8()
  match tag {
    CANON_LIFT => {
      if reader.read_u8() != CORE_SORT_FUNC {
        raise InvalidCanonSection
      }
      let core_func = reader.read_leb_u32()
      let opts = parse_opts(reader)
      let ft = reader.read_typeidx()
      Lift(core_func, opts, ft)
    }
    CANON_LOWER => {
      if reader.read_u8() != CORE_SORT_FUNC {
        raise InvalidCanonSection
      }
      let func = reader.read_leb_u32()
      let opts = parse_opts(reader)
      Lower(func, opts)
    }
    CANON_TASK_CANCEL => TaskCancel
    CANON_SUBTASK_CANCEL => SubtaskCancel(parse_canon_bool_flag(reader))
    CANON_RESOURCE_NEW => ResourceNew(reader.read_typeidx())
    CANON_RESOURCE_DROP => ResourceDrop(reader.read_typeidx())
    CANON_RESOURCE_REP => ResourceRep(reader.read_typeidx())
    CANON_CONTEXT_GET => {
      let vt = parse_context_core_valtype(reader)
      let idx = reader.read_leb_u32()
      if idx < 0 || idx >= 2 {
        raise InvalidCanonSection
      }
      ContextGet(vt, idx)
    }
    CANON_CONTEXT_SET => {
      let vt = parse_context_core_valtype(reader)
      let idx = reader.read_leb_u32()
      if idx < 0 || idx >= 2 {
        raise InvalidCanonSection
      }
      ContextSet(vt, idx)
    }
    CANON_TASK_RETURN => {
      let result = parse_canon_resultlist(reader)
      let opts = parse_opts(reader)
      TaskReturn(result, opts)
    }
    CANON_THREAD_YIELD => ThreadYield(parse_canon_bool_flag(reader))
    CANON_THREAD_INDEX => ThreadIndex
    CANON_THREAD_NEW_INDIRECT => {
      let ty = reader.read_leb_u32()
      let table = reader.read_leb_u32()
      ThreadNewIndirect(ty, table)
    }
    CANON_THREAD_RESUME_LATER => ThreadResumeLater
    CANON_THREAD_SUSPEND => ThreadSuspend(parse_canon_bool_flag(reader))
    CANON_THREAD_SUSPEND_THEN_RESUME =>
      ThreadSuspendThenResume(parse_canon_bool_flag(reader))
    CANON_THREAD_YIELD_THEN_RESUME =>
      ThreadYieldThenResume(parse_canon_bool_flag(reader))
    CANON_THREAD_SUSPEND_THEN_PROMOTE =>
      ThreadSuspendThenPromote(parse_canon_bool_flag(reader))
    CANON_THREAD_YIELD_THEN_PROMOTE =>
      ThreadYieldThenPromote(parse_canon_bool_flag(reader))
    CANON_SUBTASK_DROP => SubtaskDrop
    CANON_STREAM_NEW => StreamNew(reader.read_typeidx())
    CANON_STREAM_READ => {
      let ty = reader.read_typeidx()
      let opts = parse_opts(reader)
      StreamRead(ty, opts)
    }
    CANON_STREAM_WRITE => {
      let ty = reader.read_typeidx()
      let opts = parse_opts(reader)
      StreamWrite(ty, opts)
    }
    CANON_STREAM_CANCEL_READ =>
      StreamCancelRead(reader.read_typeidx(), parse_canon_bool_flag(reader))
    CANON_STREAM_CANCEL_WRITE =>
      StreamCancelWrite(reader.read_typeidx(), parse_canon_bool_flag(reader))
    CANON_STREAM_DROP_READABLE => StreamDropReadable(reader.read_typeidx())
    CANON_STREAM_DROP_WRITABLE => StreamDropWritable(reader.read_typeidx())
    CANON_FUTURE_NEW => FutureNew(reader.read_typeidx())
    CANON_FUTURE_READ => {
      let ty = reader.read_typeidx()
      let opts = parse_opts(reader)
      FutureRead(ty, opts)
    }
    CANON_FUTURE_WRITE => {
      let ty = reader.read_typeidx()
      let opts = parse_opts(reader)
      FutureWrite(ty, opts)
    }
    CANON_FUTURE_CANCEL_READ =>
      FutureCancelRead(reader.read_typeidx(), parse_canon_bool_flag(reader))
    CANON_FUTURE_CANCEL_WRITE =>
      FutureCancelWrite(reader.read_typeidx(), parse_canon_bool_flag(reader))
    CANON_FUTURE_DROP_READABLE => FutureDropReadable(reader.read_typeidx())
    CANON_FUTURE_DROP_WRITABLE => FutureDropWritable(reader.read_typeidx())
    CANON_ERROR_CONTEXT_NEW => ErrorContextNew(parse_opts(reader))
    CANON_ERROR_CONTEXT_DEBUG_MESSAGE =>
      ErrorContextDebugMessage(parse_opts(reader))
    CANON_ERROR_CONTEXT_DROP => ErrorContextDrop
    CANON_WAITABLE_SET_NEW => WaitableSetNew
    CANON_WAITABLE_SET_WAIT =>
      WaitableSetWait(parse_canon_bool_flag(reader), reader.read_leb_u32())
    CANON_WAITABLE_SET_POLL =>
      WaitableSetPoll(parse_canon_bool_flag(reader), reader.read_leb_u32())
    CANON_WAITABLE_SET_DROP => WaitableSetDrop
    CANON_WAITABLE_JOIN => WaitableJoin
    CANON_BACKPRESSURE_INC => BackpressureInc
    CANON_BACKPRESSURE_DEC => BackpressureDec
    0x40 | 0x41 | 0x42 => raise UnsupportedCanonOpcode(tag)
    _ => raise InvalidCanonSection
  }
}

///|
pub fn parse_canon_section(
  payload : Bytes,
) -> Array[Canon] raise ComponentParseError {
  parse_vector_section(payload, parse_canon, InvalidCanonSection)
}

///|
#derive(Debug, Eq)
pub(all) struct Start {
  func_idx : Int32
  args : Array[Int32]
  results : Int32
}

///|
pub impl Show for Start with fn output(self, logger) {
  logger.write_string(@types.compact_show_repr(Repr(self).to_string()))
}

///|
pub fn parse_start_section(payload : Bytes) -> Start raise ComponentParseError {
  let reader = Reader::Reader(payload)
  let func_idx = reader.read_leb_u32()
  let args = reader.read_vector(Reader::read_leb_u32)
  let results = reader.read_count()
  if !reader.is_eof() {
    raise InvalidStartSection
  }
  { func_idx, args, results, }
}
