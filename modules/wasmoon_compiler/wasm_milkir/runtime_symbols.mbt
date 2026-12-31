///|
/// Runtime operations required by WebAssembly lowering.
///
/// The helper identity stays typed throughout lowering. An embedding assigns
/// its external symbol spelling only when the operation enters MilkIR or
/// native lowering.
#derive(Debug, Eq)
pub(all) enum WasmRuntimeHelper {
  MemoryGrow
  MemorySize
  MemoryFill
  MemoryCopy
  MemoryInit
  DataDrop
  TableGet
  TableCallTarget
  FuncRefCallTarget
  FunctionReference
  TableGrow
  TableFill
  TableCopy
  TableInit
  ElemDrop
  CancelPoll
  AtomicWait32
  AtomicWait64
  AtomicNotify
  GcRefTest
  GcRefCast
  // Explicit heap, reference, field/index and optional value.
  // Array length takes only the heap and reference.
  GcStructGetHeap
  GcStructSetHeap
  GcArrayGetHeap
  GcArrayDataHeap
  GcStructData
  GcArraySetHeap
  GcArrayLenHeap
  GcStructNew
  GcArrayNew
  Hostcall
  GcStructGet
  GcStructSet
  GcArrayGet
  GcArraySet
  GcArrayLen
  GcArrayFill
  GcArrayCopy
  GcArrayNewData
  GcArrayNewElem
  GcArrayInitData
  GcArrayInitElem
  GcTypeCheckSubtype
  GcRegisterStructInline
  GcReserveStructFast
  GcTryArray
  GcTryArrayWide
  GcRegisterArrayInline
  GcAllocStructSlow
  GcAllocArrayFromValuesSlow
  GcAllocArraySlow
  GcStructGetV128
  GcStructSetV128
  GcArrayGetV128
  GcArraySetV128
  GcArrayFillV128
  GcAllocStructWideSlow
  GcAllocArrayWideSlow
  GcAllocArrayFromSlotsSlow
  ExceptionTryBegin
  ExceptionTryEnd
  ExceptionThrow
  ExceptionThrowTag
  ExceptionThrowRef
  ExceptionDelegate
  ExceptionGetTag
  ExceptionGetRef
  ContNew
  ContBind
  ContSuspend
  ContFinish
  ContResume
  ContResumeFinish
  ContSwitch
  ExceptionGetValue
  ExceptionGetValueCount
  ExceptionSigsetjmp
  ExceptionSpillLocals
  ExceptionGetSpilledLocal
}

///|
fn WasmRuntimeHelper::suffix(self : WasmRuntimeHelper) -> String {
  match self {
    MemoryGrow => "memory_grow"
    MemorySize => "memory_size"
    MemoryFill => "memory_fill"
    MemoryCopy => "memory_copy"
    MemoryInit => "memory_init"
    DataDrop => "data_drop"
    TableGet => "table_get"
    TableCallTarget => "table_call_target"
    FuncRefCallTarget => "funcref_call_target"
    FunctionReference => "function_reference"
    TableGrow => "table_grow"
    TableFill => "table_fill"
    TableCopy => "table_copy"
    TableInit => "table_init"
    ElemDrop => "elem_drop"
    CancelPoll => "cancel_poll"
    AtomicWait32 => "atomic_wait32"
    AtomicWait64 => "atomic_wait64"
    AtomicNotify => "atomic_notify"
    GcRefTest => "gc.ref_test"
    GcRefCast => "gc.ref_cast"
    GcStructGetHeap => "gc.struct_get_heap"
    GcStructSetHeap => "gc.struct_set_heap"
    GcArrayDataHeap => "gc.array_data_heap"
    GcStructData => "gc.struct_data"
    GcArrayGetHeap => "gc.array_get_heap"
    GcArraySetHeap => "gc.array_set_heap"
    GcArrayLenHeap => "gc.array_len_heap"
    GcStructNew => "gc.struct_new"
    GcArrayNew => "gc.array_new"
    Hostcall => "hostcall"
    GcStructGet => "gc.struct_get"
    GcStructSet => "gc.struct_set"
    GcArrayGet => "gc.array_get"
    GcArraySet => "gc.array_set"
    GcArrayLen => "gc.array_len"
    GcArrayFill => "gc.array_fill"
    GcArrayCopy => "gc.array_copy"
    GcArrayNewData => "gc.array_new_data"
    GcArrayNewElem => "gc.array_new_elem"
    GcArrayInitData => "gc.array_init_data"
    GcArrayInitElem => "gc.array_init_elem"
    GcTypeCheckSubtype => "gc.type_check_subtype"
    GcReserveStructFast => "gc.reserve_struct_fast"
    GcTryArray => "gc.try_array"
    GcTryArrayWide => "gc.try_array_wide"
    GcRegisterStructInline => "gc.register_struct_inline"
    GcRegisterArrayInline => "gc.register_array_inline"
    GcAllocStructSlow => "gc.alloc_struct_slow"
    GcAllocArrayFromValuesSlow => "gc.alloc_array_from_values_slow"
    GcAllocArraySlow => "gc.alloc_array_slow"
    GcStructGetV128 => "gc.struct_get_v128"
    GcStructSetV128 => "gc.struct_set_v128"
    GcArrayGetV128 => "gc.array_get_v128"
    GcArraySetV128 => "gc.array_set_v128"
    GcArrayFillV128 => "gc.array_fill_v128"
    GcAllocStructWideSlow => "gc.alloc_struct_wide_slow"
    GcAllocArrayWideSlow => "gc.alloc_array_wide_slow"
    GcAllocArrayFromSlotsSlow => "gc.alloc_array_from_slots_slow"
    ExceptionTryBegin => "exception.try_begin"
    ExceptionTryEnd => "exception.try_end"
    ExceptionThrow => "exception.throw"
    ExceptionThrowTag => "exception.throw_tag"
    ExceptionThrowRef => "exception.throw_ref"
    ExceptionDelegate => "exception.delegate"
    ContNew => "continuation.new"
    ContBind => "continuation.bind"
    ContSuspend => "continuation.suspend.begin"
    ContFinish => "continuation.finish"
    ContResume => "continuation.resume.begin"
    ContResumeFinish => "continuation.resume.finish"
    ContSwitch => "continuation.switch.begin"
    ExceptionGetRef => "exception.get_ref"
    ExceptionGetTag => "exception.get_tag"
    ExceptionGetValue => "exception.get_value"
    ExceptionGetValueCount => "exception.get_value_count"
    ExceptionSigsetjmp => "exception.sigsetjmp"
    ExceptionSpillLocals => "exception.spill_locals"
    ExceptionGetSpilledLocal => "exception.get_spilled_local"
  }
}

///|
/// Embedding-specific external names for WebAssembly runtime helpers.
#derive(Debug, Eq)
struct RuntimeSymbols {
  prefix : String
}

///|
pub fn RuntimeSymbols::RuntimeSymbols(prefix : String) -> RuntimeSymbols {
  { prefix, }
}

///|
pub fn RuntimeSymbols::symbol_name(
  self : RuntimeSymbols,
  helper : WasmRuntimeHelper,
) -> String {
  self.prefix + "." + helper.suffix()
}
