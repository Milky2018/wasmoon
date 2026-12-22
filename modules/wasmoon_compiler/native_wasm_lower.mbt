///|
/// Immutable native offsets are shared by compiler environments. Per-function
/// expansion state remains private to each lowering invocation.
let native_struct_view_layout : @wasm_native.StructViewLayout = {
  type_ids_offset: native_layout_field(CallableLocalTypes),
  type_count_offset: native_layout_field(CallableLocalTypeCount),
  allocation_control: native_layout_field(HeapAllocationControl),
  control_enabled: native_layout_field(AllocationControlEnabled),
  struct_views: native_layout_field(HeapStructViews),
  view_reference: native_layout_field(StructViewReference),
  view_identity: native_layout_field(StructViewIdentity),
  view_fields: native_layout_field(StructViewFields),
  view_shape: native_layout_field(StructViewShape),
  view_payload: native_layout_field(StructViewPayload),
  view_bits: native_layout_field(StructViewBits),
  registry_offset: native_layout_field(CallableRegistry),
  registry_parents: native_layout_field(RegistryParents),
  registry_type_count: native_layout_field(RegistryTypeCount),
}

///|
priv struct WasmoonNativeEnvironment {
  wasm : @wasm_native.Environment
  field_paths : Map[String, Array[Int32]]
  runtime_symbols : @wasm_milkir.RuntimeSymbols
}

///|
fn wasmoon_native_environment(
  layout : VMContextLayout,
  mutable_callee~ : ((Int32) -> Bool)?,
  debit_bound_counter~ : Bool = false,
) -> WasmoonNativeEnvironment {
  let field_paths : Map[String, Array[Int32]] = Map([])
  let runtime_symbols = wasm_runtime_symbols()
  let function_table_field = @native.EnvironmentField(
    "wasmoon.vmctx.function_table",
    Ptr64,
  )
  field_paths.set(function_table_field.name, [layout.func_table_offset])

  let gc_heap_field = @native.EnvironmentField("wasmoon.vmctx.gc_heap", Ptr64)
  field_paths.set(gc_heap_field.name, [layout.gc_heap_offset])
  let wasm = @wasm_native.Environment(
    fn(index) {
      let name = "wasm.func.\{index}"
      CodeSymbol(name)
    },
    fn(index) {
      let field = @native.EnvironmentField(
        "wasmoon.vmctx.memory.\{index}.base",
        Ptr64,
      )
      let path = if index == 0 {
        [layout.memory0_base_offset]
      } else {
        [layout.memories_offset, index * layout.pointer_stride, 0]
      }
      field_paths.set(field.name, path)
      field
    },
    function_table_field,
    fn(index) {
      let field = @native.EnvironmentField(
        "wasmoon.vmctx.table.\{index}.base",
        Ptr64,
      )
      let path = if index == 0 {
        [layout.table0_base_offset]
      } else {
        [layout.tables_offset, index * layout.pointer_stride]
      }
      field_paths.set(field.name, path)
      field
    },
    fn(index) {
      let field = @native.EnvironmentField(
        "wasmoon.vmctx.table.\{index}.size",
        I64,
      )
      let path = if index == 0 {
        [layout.table0_elements_offset]
      } else {
        [layout.table_sizes_offset, index * layout.pointer_stride]
      }
      field_paths.set(field.name, path)
      field
    },
    fn(helper) { ExternalSymbol(runtime_symbols.symbol_name(helper)) },
    mutable_callee~,
    // The C helpers publish only after the process verification setting has
    // resolved to ordinary mode. Allocation fault injection changes only
    // allocation attempts; it cannot change the verification setting.
    ordinary_view_publication=true,
    indirect_targets=if layout.table0_base_offset >= 0 &&
      layout.table0_base_offset != 255 &&
      layout.table0_elements_offset >= 0 &&
      layout.table0_elements_offset != 255 {
      Some({
        table_base: layout.table0_base_offset,
        table_size: layout.table0_elements_offset,
        local_types: native_layout_field(CallableLocalTypes),
        local_count: native_layout_field(CallableLocalTypeCount),
        registry: native_layout_field(CallableRegistry),
        origin: native_layout_field(RegistryFunctionOrigin),
        span: native_layout_field(RegistryDirectSpan),
        positions: native_layout_field(RegistryFunctionPositions),
        pointers: native_layout_field(RegistryFunctionPointers),
        first_reference: @context_layout.encode_store_funcref(0).reinterpret_as_uint64(),
        pointer_limit: @context_layout.EXCEPTION_REF_TAG.reinterpret_as_uint64(),
      })
    } else {
      None
    },
    heap_cast_pages=Some(native_layout_field(HeapIdentityPages)),
    offset_refs=if @context_layout.offset_references_enabled() {
      Some({
        directory: native_layout_field(HeapOffsetIds),
        view_directory: native_layout_field(HeapOffsetViewIds),
        struct_bindings: native_layout_field(OffsetStructBindings),
        header_flags: native_layout_field(HeaderFlags),
        header_reserved: native_layout_field(HeaderReserved),
        header_size: native_layout_field(HeaderSize),
      })
    } else {
      None
    },
    struct_views=Some(native_struct_view_layout),
    array_views=Some({
      allocation_control: native_layout_field(HeapAllocationControl),
      control_enabled: native_layout_field(AllocationControlEnabled),
      array_views: native_layout_field(HeapArrayViews),
      view_reference: native_layout_field(ArrayViewReference),
      view_payload: native_layout_field(ArrayViewPayload),
      view_bits: native_layout_field(ArrayViewBits),
      view_stride: native_layout_field(ArrayViewStride),
    }),
    inline_heap=Some({
      type_ids_offset: native_layout_field(CallableLocalTypes),
      type_count_offset: native_layout_field(CallableLocalTypeCount),
      bump_offset: layout.gc_heap_ptr_offset,
      data: native_layout_field(HeapData),
      size: native_layout_field(HeapSize),
      capacity: native_layout_field(HeapCapacity),
      collection_limit: native_layout_field(HeapCollectionLimit),
      layouts: native_layout_field(HeapLayouts),
      layout_capacity: native_layout_field(HeapLayoutCapacity),
      object_count: native_layout_field(HeapObjectCount),
      live_objects: native_layout_field(HeapLiveObjects),
      live_count: native_layout_field(HeapLiveCount),
      total_allocations: native_layout_field(HeapTotalAllocations),
      quota_denied: native_layout_field(HeapQuotaDenied),
      byte_reservation: native_layout_field(HeapByteReservation),
      object_reservation: native_layout_field(HeapObjectReservation),
      allocation_control: native_layout_field(HeapAllocationControl),
      control_enabled: native_layout_field(AllocationControlEnabled),
      control_attempts: native_layout_field(AllocationControlAttempts),
      page_offsets: native_layout_field(IdentityPageOffsets),
      page_types: native_layout_field(IdentityPageTypes),
      page_live_count: native_layout_field(IdentityPageLiveCount),
      layout_kind: native_layout_field(TypeLayoutKind),
      layout_count: native_layout_field(TypeLayoutCount),
      layout_size: native_layout_field(TypeLayoutSize),
      layout_shape: native_layout_field(TypeLayoutPrefixShape),
      identity_page_bits: native_layout_field(IdentityPageBits),
      identity_window_limit: native_layout_field(HeapIdentityWindowLimit),
      identity_window_page: native_layout_field(HeapIdentityWindowPage),
    }),
    prepared_arrays=true,
    gc_array_regions=true,
    debit_bound_counter~,
    exclusive_poll_controls=true,
    poll_budget_offset=Some(PollLayoutField::PollBudget.offset()),
    gc_heap_field=if layout.gc_heap_offset >= 0 && layout.gc_heap_offset != 255 {
      Some(gc_heap_field)
    } else {
      None
    },
    global_cell_field=if layout.inline_globals_offset >= 0 {
      Some(fn(index) {
        let field = @native.EnvironmentField(
          "wasmoon.vmctx.global.\{index}.cell",
          Ptr64,
        )
        field_paths.set(field.name, [
          layout.inline_globals_offset + index * layout.global_value_stride,
        ])
        field
      })
    } else {
      None
    },
  )
  { wasm, field_paths, runtime_symbols, }
}

///|
fn wasmoon_allocation_symbols(
  environment : WasmoonNativeEnvironment,
) -> Array[@native.ExternalSymbol] {
  [
    ExternalSymbol(environment.runtime_symbols.symbol_name(GcAllocStructSlow)),
    ExternalSymbol(
      environment.runtime_symbols.symbol_name(GcAllocArrayFromValuesSlow),
    ),
    ExternalSymbol(environment.runtime_symbols.symbol_name(GcAllocArraySlow)),
  ]
}

///|
fn wasmoon_call_abi(
  environment : WasmoonNativeEnvironment,
  function_index : Int32,
) -> @native_lowering.CallAbiElaboration {
  let hidden_safepoints : Array[@native_lowering.HiddenSafepointAbi] = []
  for symbol in wasmoon_allocation_symbols(environment) {
    hidden_safepoints.push(
      HiddenSafepointAbi(symbol, AllocationOperands, owner=function_index),
    )
  }
  CallAbiElaboration(
    function_frame=FunctionRootFrameAbi(
      ExternalSymbol(gc_function_frame_enter_symbol()),
      ExternalSymbol(gc_function_frame_leave_symbol()),
      preserves_mask=true,
      inline_layout=Some({
        execution_offset: PollLayoutField::Execution.offset(),
        active_offset: PollLayoutField::Controls.offset(),
        head_offset: PollLayoutField::FrameHead.offset(),
      }),
    ),
    hidden_safepoints~,
    scoped_root_limit=4,
  )
}

///|
fn lower_wasm_body_to_sink(
  function : @milkir.Function,
  validation_context : @wasm_milkir.WasmValidationContext,
  environment : WasmoonNativeEnvironment,
  sink : @native_lowering.TargetSink,
  function_index : Int32,
  record_metrics : Bool,
) -> Unit raise JitPipelineError {
  let tick = target_metrics_tick(record_metrics)
  @wasm_native.lower_to_sink(
    function,
    validation_context,
    environment.wasm,
    sink,
    call_abi=wasmoon_call_abi(environment, function_index),
    verify_input=compiler_validation(),
    on_event=if record_metrics && @perf.detail_enabled() {
      native_lower_metrics_observer()
    } else {
      fn(_) { () }
    },
  ) catch {
    error => raise NativeLoweringFailed(cause=error)
  }
  record_target_stage(NativeLowering, tick) |> ignore
}

///|
fn NativeCompiler::wasm_lowering_environment(
  self : NativeCompiler,
  debit_bound_counter~ : Bool,
) -> (WasmoonNativeEnvironment, @vcode.LoweringContext) raise JitPipelineError {
  let cached = if debit_bound_counter {
    self.countdown_environment
  } else {
    self.default_environment
  }
  if cached is Some(existing) {
    return existing
  }
  let environment = wasmoon_native_environment(
    self.context_layout,
    mutable_callee=self.mutable_callee,
    debit_bound_counter~,
  )
  let context = native_lowering_context(self.backend.target()).with_environment_field_resolver(field => {
      environment.field_paths.get(field.name)
    },
  )
  let pair = (environment, context)
  if debit_bound_counter {
    self.countdown_environment = Some(pair)
  } else {
    self.default_environment = Some(pair)
  }
  pair
}

///|
fn NativeCompiler::compile_wasm_body(
  self : NativeCompiler,
  function : @milkir.Function,
  validation_context : @wasm_milkir.WasmValidationContext,
  function_index~ : Int32,
  record_metrics~ : Bool = false,
  countdown_calls? : @aarch64_target.CountdownCalls,
  diagnostics~ : NativeObserver? = None,
) -> (@code_object.UnlinkedCodeObject, Int32) raise JitPipelineError {
  let environment_tick = detail_metrics_tick(record_metrics)
  let (environment, context) = self.wasm_lowering_environment(
    debit_bound_counter=countdown_calls is Some(_),
  )
  record_compile_subphase("native_environment", environment_tick)
  let signature = @milkir_native.function_signature(function, environment_parameters=[
    (0, Ptr64),
  ])
  let target_lower_tick : Ref[@perf.PerfTick?] = { val: None, }
  let metrics = if record_metrics {
    target_compile_metrics_observer(target_lower_tick)
  } else {
    fn(_) { () }
  }
  let observer = if self.on_stage is Some(report) {
    fn(event : @vcode.TargetCompileEvent) {
      match event {
        RegallocStarted => report(function_index, Regalloc)
        EmissionStarted => report(function_index, Codegen)
        _ => ()
      }
      metrics(event)
    }
  } else {
    metrics
  }
  let detail = match diagnostics {
    Some(d) => d.detail
    None => NoVCode
  }
  let renderings : Ref[(String, String)?]? = if detail is NoVCode {
    None
  } else {
    Some(Ref(None))
  }
  let (object, frame_size) = self.backend.compile(
    function.name,
    Internal,
    signature,
    context,
    sink => {
      lower_wasm_body_to_sink(
        function, validation_context, environment, sink, function_index, record_metrics,
      )
      target_lower_tick.val = target_metrics_tick(record_metrics)
    },
    countdown_calls?,
    preserve_live_for=ExternalSymbol(
      environment.runtime_symbols.symbol_name(CancelPoll),
    ),
    on_event=observer,
    verify=compiler_validation,
    include_allocation=detail is Allocated,
    on_diagnostics=renderings.map(output => {
      fn(selected, allocated) { output.val = Some((selected, allocated)) }
    }),
  )
  if diagnostics is Some(d) {
    let strings = renderings.map(output => output.val.unwrap())
    (d.on_native)({
      object,
      target_vcode: strings.map(pair => pair.0),
      allocated_vcode: if detail is Allocated {
        strings.map(pair => pair.1)
      } else {
        None
      },
    })
  }
  (object, frame_size)
}

///|
/// Inspect Wasm MilkIR through the production compiler. Legacy layout and the
/// unknown owner index remain defaults for existing standalone callers; module
/// diagnostics should use a shaped NativeCompiler and the absolute function index.
pub fn compile_wasm_body_diagnostics_for_target(
  function : @milkir.Function,
  validation_context : @wasm_milkir.WasmValidationContext,
  target : NativeTarget,
  context_shape~ : ContextShape = Legacy,
  function_index~ : Int32 = -1,
) -> JitPipelineDiagnostics raise JitPipelineError {
  NativeCompiler(target, context_shape~).diagnose_wasm_body(
    function,
    validation_context,
    function_index~,
  )
}

///|
/// Observe the production pipeline with this compiler's target and context layout.
pub fn NativeCompiler::diagnose_wasm_body(
  self : NativeCompiler,
  function : @milkir.Function,
  validation_context : @wasm_milkir.WasmValidationContext,
  function_index~ : Int32,
) -> JitPipelineDiagnostics raise JitPipelineError {
  let mut diagnostics = None
  let _ = self.compile_wasm_body(
    function,
    validation_context,
    function_index~,
    diagnostics=Some({
      detail: Allocated,
      on_native: fn(snapshot) {
        diagnostics = Some(JitPipelineDiagnostics::{
          unlinked: snapshot.object,
          target_vcode: snapshot.target_vcode.unwrap(),
          allocated_vcode: snapshot.allocated_vcode.unwrap(),
          code_object: snapshot.code_object(),
          machine_code: snapshot.machine_code(),
        })
      },
    }),
  )
  diagnostics.unwrap()
}
