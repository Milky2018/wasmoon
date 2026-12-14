///|
/// Compiled function data for HTML report
priv struct CompiledFunc {
  name : String
  type_str : String
  source : String // WAT source code
  ir : String
  ir_opt : String
  vcode : String
  regalloc : String
  code_object : String
  mc : String
}

///|
/// Explore WASM compilation process
pub async fn run_explore(
  wasm_path : String,
  func_index : Int32?,
  opt_level : Int32,
  stages : Array[String],
  html_output~ : Bool,
  debug~ : Bool,
  formbt~ : Bool = false,
  target_name~ : String = "host",
  invoke~ : String? = None,
  closed_store~ : Bool = true,
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  actual_memory_max~ : Int32? = None,
) -> Int32 {
  let (mod_, source_module, instruction_sources) = load_module_with_binary_from_path(
    wasm_path,
    collect_sources=true,
  ) catch {
    e => {
      @logger.error("loading module: \{e}")
      return 1
    }
  }
  let validated = validate_module_for_execution(mod_) catch {
    e => {
      @logger.error("validating module: \{e}")
      return 1
    }
  }
  let imports = @types.count_func_imports(mod_.imports)
  let end = imports + mod_.codes.length()
  if func_index is Some(idx) && (idx < imports || idx >= end) {
    @logger.error("function index \{idx} out of range (\{imports}..\{end - 1})")
    return 1
  }
  let local_compile_mask = if invoke is Some(name) {
    guard find_exported_func_idx(mod_, name) is Some(root) else {
      @logger.error("exported function '\{name}' not found")
      return 1
    }
    build_compile_mask(mod_, [root])
  } else {
    None
  }
  if func_index is Some(idx) &&
    local_compile_mask is Some(mask) &&
    !mask[idx - imports] {
    @logger.error("function \{idx} is outside the selected compilation")
    return 1
  }
  let target : @wasmoon_jit.NativeTarget? = match target_name {
    "x64" => Some(X64)
    "aarch64" => Some(AArch64)
    _ => None
  }
  let closed_table = use_closed_table(mod_, closed_store~, formbt~, opt_level~)
  if !html_output {
    println("Exploring compilation: \{wasm_path}")
    println("=".repeat(60))
    println("Module loaded: \{mod_.codes.length()} functions")
    println("")
  }
  let compiled_funcs : Array[CompiledFunc] = []
  let failed = collect_explore_report(
    mod_,
    func_index,
    stages,
    html_output~,
    compiled_funcs,
    fn(observer) raise @wasmoon_jit.JITCompileError {
      let _ = compile_validated_module_to_jit(
        validated,
        debug~,
        dump_on_trap=false,
        opt_level~,
        formbt~,
        closed_table~,
        local_compile_mask~,
        target~,
        source_module~,
        instruction_sources~,
        actual_memory_max~,
        enable_cancellation~,
        nan_canonicalization~,
        on_debug=if debug { Some(@logger.plain_error) } else { None },
        diagnostics=Some(observer),
      )
    },
  ) catch {
    error => {
      @logger.error("JIT compilation failed: \{error}")
      true
    }
  }
  // Generate HTML report if requested
  if html_output {
    // Generate output path from input file: foo.wat -> foo.html
    let path = if wasm_path.has_suffix(".wat") {
      wasm_path[:wasm_path.length() - 4].to_owned() + ".html"
    } else if wasm_path.has_suffix(".wasm") {
      wasm_path[:wasm_path.length() - 5].to_owned() + ".html"
    } else {
      wasm_path + ".html"
    }
    let html = generate_html_report(compiled_funcs)
    @fs.write_text(path, html) catch {
      message => {
        @logger.error("writing HTML report: \{message}")
        return 1
      }
    }
    println("HTML report written to: \{path}")
  }
  if failed {
    1
  } else {
    0
  }
}

///|
/// Stream text reports as the compiler finishes each function. HTML needs
/// the full list, including any native errors from earlier functions.
fn collect_explore_report(
  mod_ : @types.Module,
  func_index : Int32?,
  stages : Array[String],
  html_output~ : Bool,
  compiled_funcs : Array[CompiledFunc],
  compile : (@wasmoon_jit.JitDiagnosticsObserver) -> Unit raise @wasmoon_jit.JITCompileError,
) -> Bool raise @wasmoon_jit.JITCompileError {
  let imports = @types.count_func_imports(mod_.imports)
  let mut render_failed = false
  let mut first_lowering_error : (Int32, String)? = None
  fn observe(event : @wasmoon_jit.JitFunctionDiagnostics) -> Unit {
    let index = event.index
    let ir = event.milkir.unwrap_or("")
    let ir_opt = event.optimized.unwrap_or("")
    let native = event.native
    let name = @wasmoon_jit.jit_function_name(mod_, index)
    let type_str = format_func_type(
      mod_.validated_func_type_at(mod_.funcs[index - imports]),
    )
    let (vcode, regalloc, code_object, mc) = match native {
      Ok(d) =>
        (
          d.target_vcode.unwrap_or(""),
          d.allocated_vcode.unwrap_or(""),
          if html_output || stages.is_empty() || stages.contains("code-object") {
            d.code_object()
          } else {
            ""
          },
          if html_output || stages.is_empty() || stages.contains("mc") {
            d.machine_code()
          } else {
            ""
          },
        )
      Err(message) => {
        if first_lowering_error is None {
          first_lowering_error = Some((index, message))
        }
        let text = "Native pipeline error: \{message}"
        @logger.error("function \{index}: \{text}")
        (text, text, text, text)
      }
    }
    let source = if html_output ||
      stages.is_empty() ||
      stages.contains("source") {
      @core_wat.render_function(mod_, index) catch {
        error => {
          render_failed = true
          @logger.error("rendering function \{index} as WAT: \{error}")
          return
        }
      }
    } else {
      ""
    }
    if html_output {
      compiled_funcs.push({
        name,
        type_str,
        source,
        ir,
        ir_opt,
        vcode,
        regalloc,
        code_object,
        mc,
      })
      return
    }
    println("")
    println("╔" + "═".repeat(58) + "╗")
    println("║  \{name} \{type_str}")
    println("╚" + "═".repeat(58) + "╝")
    fn show(keys : ArrayView[String], title : String, text : String) {
      if stages.is_empty() || keys.any(key => stages.contains(key)) {
        println("")
        println("── \{title} ──")
        println(text)
      }
    }
    show(["source"], "WAT Source", source)
    show(["milkir", "ir"], "MilkIR", ir)
    show(["opt-milkir", "opt-ir"], "Optimized MilkIR", ir_opt)
    if native is Ok(_) {
      show(["vcode"], "Target VCode", vcode)
      show(["allocated-vcode", "regalloc"], "Allocated Target VCode", regalloc)
      show(["code-object"], "Unlinked Code Object", code_object)
      show(["mc"], "Unlinked Machine Code", mc)
    }
  }
  let all = html_output || stages.is_empty()
  compile({
    function_index: func_index,
    on_function: observe,
    milkir: all || stages.contains("milkir") || stages.contains("ir"),
    optimized: all || stages.contains("opt-milkir") || stages.contains("opt-ir"),
    vcode: if all ||
      stages.contains("allocated-vcode") ||
      stages.contains("regalloc") {
      Allocated
    } else if stages.contains("vcode") {
      Selected
    } else {
      NoVCode
    },
  }) catch {
    LoweringFailed(index, message) if first_lowering_error ==
      Some((index, message)) => ()
    error => raise error
  }
  render_failed || first_lowering_error is Some(_)
}

///|
fn format_func_type(ft : @types.FuncType) -> String {
  let params = ft.params.map(fn(t) { t.to_string() }).join(", ")
  let results = ft.results.map(fn(t) { t.to_string() }).join(", ")
  "(\{params}) -> (\{results})"
}
