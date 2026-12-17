///|
/// The version this binary reports, kept equal to `modules/wasmoon/moon.mod`
/// by `scripts/cli_behavior_test.mbtx`. MoonBit gives the program no way
/// to read its own module manifest, so the manifest stays the single source
/// of truth and the test is what keeps this copy from drifting.
const WASMOON_VERSION : String = "0.24.0"

///|
/// Print usage text as a diagnostic.
///
/// Usage shown after a mistake is a diagnostic, not output: it goes to
/// stderr so a redirected stdout keeps carrying data only. An explicit
/// `help` command still prints to stdout, where the user asked for it.
fn write_usage(help_msg : String) -> Unit {
  for line in help_msg.split("\n") {
    @logger.plain_error(line.to_owned())
  }
}

///|
/// Reject a value outside a fixed set.
///
/// `@argparse` does not yet support choice constraints, so fixed vocabularies
/// are the only command-line validation left outside the command schema.
fn require_choice(
  label : String,
  value : String,
  allowed : Array[String],
) -> Unit {
  if !allowed.contains(value) {
    @logger.error(
      "invalid value for \{label}: '\{value}' (expected one of: \{allowed.join(", ")})",
    )
    write_usage(build_command().render_help())
    @env.exit(2)
  }
}

///|
/// Values accepted by `explore --stage`.
let stage_choices : Array[String] = [
  "asm", "all", "source", "ir", "opt-ir", "vcode", "allocated-vcode", "regalloc",
  "code-object", "mc", "milkir", "opt-milkir",
]

///|
let target_choices : Array[String] = ["host", "x64", "aarch64"]

///|
let config_action_choices : Array[String] = ["show", "path", "init"]

///|
let error_format_choices : Array[String] = ["text", "json"]

///|
/// The command tree.
///
/// `version` is what the built-in `-V`/`--version` prints, so the flag needs
/// no handling of its own: `@argparse` writes it to stdout and exits 0.
fn build_command() -> @argparse.Command {
  let required = @argparse.ValueRange::single()
  let wasm : @argparse.OptionArg = OptionArg(
    "wasm",
    short='W',
    action=Append,
    about="Core Wasm features (-W help)",
  )
  let optimize : @argparse.OptionArg = OptionArg(
    "optimize",
    short='O',
    action=Append,
    about="Optimization options (-O help)",
  )
  let debug : @argparse.OptionArg = OptionArg(
    "debug",
    short='D',
    action=Append,
    about="Debug options (-D help)",
  )
  let formbt : @argparse.FlagArg = FlagArg(
    "formbt",
    about="Tune JIT code generation for MoonBit linear-memory Wasm",
  )
  Command(
    "wasmoon",
    about="WebAssembly Runtime in MoonBit",
    version=WASMOON_VERSION,
    subcommand_required=true,
    subcommands=[
      Command(
        "serve",
        about="Serve a WASI HTTP 0.3 component",
        positionals=[
          PositionArg("file", about="HTTP service component", num_args=required),
        ],
        options=[
          optimize,
          wasm,
          OptionArg(
            "middleware",
            action=Append,
            about="Middleware component, outermost first (repeatable)",
          ),
          OptionArg(
            "env",
            action=Append,
            about="Guest environment entry in NAME=VALUE form",
          ),
          OptionArg("addr", about="Listen address", default_values=[
            "127.0.0.1:8080",
          ]),
          OptionArg(
            "network",
            about="Outgoing HTTP capability: deny, loopback, or all",
            default_values=["deny"],
          ),
        ],
        flags=[formbt, FlagArg("no-jit", about="Use the interpreter")],
      ),
      Command(
        "run",
        about="Run a WebAssembly module",
        positionals=[
          PositionArg(
            "file",
            about="Path to WASM or WAT file",
            num_args=required,
          ),
          PositionArg(
            "args",
            about="Arguments passed through to the module",
            num_args=ValueRange(lower=0),
            allow_hyphen_values=true,
          ),
        ],
        options=[
          optimize,
          wasm,
          debug,
          OptionArg(
            "engine",
            about="Core execution engine: jit (default), interp, baseline or tiered",
            conflicts_with=["no-jit"],
          ),
          OptionArg("invoke", about="Function to invoke"),
          OptionArg(
            "explore-output",
            about="Write a fresh JIT report for the main module to this HTML file (bypasses cache)",
            conflicts_with=["no-jit"],
          ),
          OptionArg(
            "arg",
            action=Append,
            about="Arguments to pass to the function (can be repeated)",
            allow_hyphen_values=true,
          ),
          OptionArg(
            "preload",
            action=Append,
            about="Preload module as NAME=PATH (can be repeated)",
          ),
          OptionArg(
            "dir",
            action=Append,
            about="Grant access to directory (HOST_DIR or HOST_DIR::GUEST_DIR)",
          ),
          OptionArg(
            "dir-ro",
            action=Append,
            about="Grant read-only access (HOST_DIR or HOST_DIR::GUEST_DIR)",
          ),
          OptionArg(
            "env",
            action=Append,
            about="Pass environment variable to WASM module (NAME=VALUE)",
          ),
          OptionArg(
            "wasi",
            short='S',
            action=Append,
            about="WASI option (e.g., inherit-env, inherit-stdin)",
          ),
        ],
        flags=[
          formbt,
          FlagArg(
            "dump-on-trap",
            about="On JIT trap, dump MilkIR/VCode/MC for the failing function",
          ),
          FlagArg(
            "dwarf",
            about="Generate DWARF debug info for JIT code (enables LLDB stack traces)",
          ),
          FlagArg("no-jit", about="Disable JIT compilation (use interpreter)"),
        ],
      ),
      Command(
        "test",
        about="Run WebAssembly test script (.wast format)",
        options=[optimize, wasm],
        positionals=[
          PositionArg("file", about="Path to WAST file", num_args=required),
        ],
        flags=[
          formbt,
          FlagArg("no-jit", about="Disable JIT compilation (use interpreter)"),
          FlagArg("canonicalize-nans", about="Canonicalize arithmetic NaNs"),
          FlagArg("stack-switching", about="Enable typed continuations"),
          FlagArg(
            "wasmtime-validation",
            about="Include Wasmtime engine build restrictions in assert_invalid",
          ),
          FlagArg(
            "no-bulk-memory",
            about="Disable bulk-memory instructions and passive segments",
          ),
          FlagArg(
            "show-success",
            about="Print successful assertions (default: only print failures)",
          ),
        ],
      ),
      Command("disasm", about="Disassemble a WASM or WAT file to text format", positionals=[
        PositionArg("file", about="Path to WASM or WAT file", num_args=required),
      ]),
      Command(
        "component",
        about="Parse a WebAssembly component and print a summary",
        positionals=[
          PositionArg("file", about="Path to component file", num_args=required),
        ],
        options=[
          optimize,
          wasm,
          OptionArg(
            "debug",
            short='D',
            action=Append,
            about="HTTP diagnostics (-D logging)",
            requires=["http"],
          ),
          OptionArg(
            "invoke",
            about="Invoke export or interface#function with typed JSON arguments",
          ),
          OptionArg(
            "arg",
            action=Append,
            about="Command strings for --run or typed JSON values for --invoke",
            allow_hyphen_values=true,
          ),
          OptionArg(
            "env",
            action=Append,
            about="Command environment entry in NAME=VALUE form",
            requires=["run"],
          ),
          OptionArg(
            "dir",
            action=Append,
            about="Preopen HOST_DIR or HOST_DIR::GUEST_DIR",
            requires=["run"],
          ),
          OptionArg(
            "network",
            about="Network capability: deny (default), loopback, or all",
            requires=["run"],
          ),
          OptionArg(
            "error-format",
            about="Component command output format: text (default) or json",
            default_values=["text"],
          ),
        ],
        flags=[
          FlagArg(
            "no-component-implements",
            about="Disable the component implements proposal",
          ),
          formbt,
          FlagArg("dump", about="Print the parsed component structure"),
          FlagArg("validate", about="Validate the component after parsing"),
          FlagArg("http", about="Enable WASI HTTP interfaces for the command", requires=[
            "run",
          ]),
          FlagArg(
            "run",
            about="Run a pinned WASI Preview 2 or Preview 3 command component",
          ),
          FlagArg(
            "no-jit",
            about="Disable JIT compilation for synchronous component core functions",
            requires=["run"],
          ),
          FlagArg(
            "no-wit-names",
            about="Disable WIT name validation (kebab-case/package-name checks)",
          ),
        ],
        groups=[
          ArgGroup("jit-profile", multiple=true, args=["formbt", "optimize"], requires=[
            "execution",
          ]),
          ArgGroup("execution", multiple=false, args=["run", "invoke"], conflicts_with=[
            "dump", "validate",
          ]),
        ],
      ),
      Command(
        "component-test",
        about="Run a component WAST or JSON test script",
        positionals=[
          PositionArg(
            "file",
            about="Path to component test script",
            num_args=required,
          ),
        ],
        options=[
          optimize,
          wasm,
          OptionArg(
            "error-format",
            about="component-test output format: text (default) or json",
            default_values=["text"],
          ),
        ],
        flags=[
          formbt,
          FlagArg(
            "no-jit",
            about="Use the core interpreter for all component test calls",
          ),
          FlagArg(
            "no-component-implements",
            about="Disable the component implements proposal",
          ),
        ],
      ),
      Command(
        "explore",
        about="Inspect fresh JIT compilation without executing the module",
        positionals=[
          PositionArg(
            "file",
            about="Path to WASM or WAT file",
            num_args=required,
          ),
        ],
        options=[
          optimize,
          wasm,
          debug,
          OptionArg(
            "codegen",
            short='C',
            action=Append,
            about="Code generation options (-C help)",
          ),
          OptionArg(
            "entry",
            about="Compile from this export and initialization roots without running",
            conflicts_with=["invoke"],
          ),
          OptionArg("invoke", hidden=true),
          OptionArg(
            "output",
            short='o',
            about="Write text or HTML to this file",
          ),
          OptionArg(
            "func",
            allow_hyphen_values=true,
            about="Show one function by absolute index, debug name or export",
          ),
          OptionArg(
            "memory-max",
            about="Advanced: maximum pages of memory 0 (0 to 4294967295)",
            allow_hyphen_values=true,
          ),
          OptionArg(
            "stage",
            short='s',
            action=Append,
            about="Repeat for source, milkir, opt-milkir, vcode, allocated-vcode, code-object, asm, mc or all (default summary in text, all in HTML)",
          ),
          OptionArg(
            "target",
            about="Native target to inspect: host, x64, aarch64",
            default_values=["host"],
          ),
        ],
        flags=[
          formbt,
          FlagArg(
            "open-store",
            about="Advanced: disable private table specialization as with run --preload",
          ),
          FlagArg(
            "enable-cancellation",
            about="Advanced: compile with cancellation safepoints",
          ),
          FlagArg(
            "canonicalize-nans",
            about="Advanced: canonicalize arithmetic NaNs",
          ),
          FlagArg(
            "html",
            about="Write an interactive report (default: <module>.html)",
          ),
        ],
      ),
      Command("settings", about="Display available compiler settings"),
      Command("config", about="Manage configuration", positionals=[
        PositionArg("action", about="Action: show, path, init", default_values=[
          "show",
        ]),
      ]),
    ],
  )
}

///|
async fn main {
  let argv = @env.args()[1:]
  if @options.group_help(argv) is Some(help) {
    println(help)
    return
  }
  let matches = build_command().parse(argv~) catch {
    err => {
      if legacy_debug_hint(argv) is Some(hint) {
        @logger.plain_error(hint)
      }
      write_usage(err.to_string())
      @env.exit(2)
      return
    }
  }
  guard matches.subcommand is Some((command, args)) else { return }
  let features = resolve_options(command, args) catch {
    OptionError(message) => {
      @logger.error(message)
      @env.exit(2)
    }
  }
  let uses_http = match matches.subcommand {
    Some(("serve", _)) => true
    Some(("component", sub)) =>
      sub.flags.get("run") is Some(true) && sub.flags.get("http") is Some(true)
    _ => false
  }
  if uses_http {
    if matches.subcommand is Some(("component", sub)) &&
      sub.flags.get("logging") is Some(true) {
      @logger.enable_debug()
    }
    @async_native.install_event_loop() catch {
      error => {
        @logger.error("Failed to initialize host event loop: \{error}")
        @env.exit(1)
      }
    }
  }
  // The CLI owns stdin for the duration of guest execution. Embedders retain
  // shared-input behavior unless they explicitly claim exclusive consumption.
  let exclusive_input = match matches.subcommand {
    Some(("component", sub)) if sub.flags.get("run") is Some(true) =>
      @host_io.claim_exclusive_input(0) == 0
    _ => false
  }
  let status = match matches.subcommand {
    Some(("serve", sub)) => {
      let network = sub.values["network"][0]
      require_choice("--network", network, ["deny", "loopback", "all"])
      @commands.serve_http(
        sub.values["file"][0],
        sub.values.get("middleware").unwrap_or([]),
        sub.values["addr"][0],
        network,
        !(sub.flags.get("no-jit") is Some(true)),
        formbt=sub.flags.get("formbt") is Some(true),
        envs=sub.values.get("env").unwrap_or([]),
        features~,
        component_implements=sub.flags
          .get("component-implements")
          .unwrap_or(true),
      ) catch {
        error => {
          @logger.error("HTTP server failed: \{error}")
          1
        }
      }
    }
    Some(("run", sub)) =>
      @commands.run_with_options(
        sub.values["file"][0],
        {
          explore_output: sub.values
          .get("explore-output")
          .map(values => values[0]),
          invoke: sub.values.get("invoke").map(values => values[0]),
          func_args: sub.values.get("arg").unwrap_or([]),
          wasm_args: sub.values.get("args").unwrap_or([]),
          preloads: sub.values.get("preload").unwrap_or([]),
          dirs: sub.values.get("dir").unwrap_or([]),
          envs: sub.values.get("env").unwrap_or([]),
          wasi_options: sub.values.get("wasi").unwrap_or([]),
          debug: sub.flags.get("logging") is Some(true),
          nan_canonicalization: sub.flags.get("nan-canonicalization")
          is Some(true),
          dump_on_trap: sub.flags.get("dump-on-trap") is Some(true),
          use_jit: !(sub.flags.get("no-jit") is Some(true)),
          opt_level: @options.DEFAULT_OPT_LEVEL,
          enable_dwarf: sub.flags.get("debug-info") is Some(true),
          formbt: sub.flags.get("formbt") is Some(true),
          readonly_dirs: sub.values.get("dir-ro").unwrap_or([]),
          features,
        },
        nova=match sub.values.get("engine") {
          Some(["baseline"]) => Some(Baseline)
          Some(["tiered"]) => Some(Tiered)
          _ => None
        },
      )
    Some(("test", sub)) =>
      @commands.run_testsuite(
        sub.values["file"][0],
        use_jit=!(sub.flags.get("no-jit") is Some(true)),
        show_success=sub.flags.get("show-success") is Some(true),
        features~,
        formbt=sub.flags.get("formbt") is Some(true),
        wasmtime_validation=sub.flags.get("wasmtime-validation") is Some(true),
        nan_canonicalization=sub.flags.get("nan-canonicalization") is Some(true),
      )
    Some(("disasm", sub)) => @commands.run_disasm(sub.values["file"][0])
    Some(("component", sub)) => {
      let file_path = sub.values["file"][0]
      let error_format_name = sub.values["error-format"][0]
      require_choice("--error-format", error_format_name, error_format_choices)
      let error_format : @commands.ComponentErrorFormat = if error_format_name ==
        "json" {
        Json
      } else {
        Text
      }
      let component_args = sub.values.get("arg").unwrap_or([])
      let wit_names = !(sub.flags.get("no-wit-names") is Some(true))
      let component_implements = sub.flags
        .get("component-implements")
        .unwrap_or(true)
      if sub.values.get("invoke") is Some([export_path]) {
        @commands.run_component_invoke_command(
          file_path,
          export_path,
          component_args,
          wit_names,
          error_format,
          formbt=sub.flags.get("formbt") is Some(true),
          component_implements~,
          features~,
        )
      } else if sub.flags.get("run") is Some(true) {
        let network = match sub.values.get("network") {
          Some([value]) => value
          None => "deny"
          _ => abort("argparse returned multiple values for network")
        }
        require_choice("--network", network, ["deny", "loopback", "all"])
        if sub.flags.get("http") is Some(true) {
          @commands.run_http_component_command(
            file_path,
            component_args,
            sub.values.get("env").unwrap_or([]),
            sub.values.get("dir").unwrap_or([]),
            network,
            !(sub.flags.get("no-jit") is Some(true)),
            error_format,
            wit_names~,
            formbt=sub.flags.get("formbt") is Some(true),
            component_implements~,
            features~,
          )
        } else {
          @commands.run_wasi_component_command(
            file_path,
            component_args,
            sub.values.get("env").unwrap_or([]),
            sub.values.get("dir").unwrap_or([]),
            network,
            wit_names,
            error_format,
            formbt=sub.flags.get("formbt") is Some(true),
            component_implements~,
            features~,
            use_jit=!(sub.flags.get("no-jit") is Some(true)),
          )
        }
      } else {
        @commands.run_component_command(
          file_path,
          dump=sub.flags.get("dump") is Some(true),
          validate=sub.flags.get("validate") is Some(true),
          wit_names~,
          error_format,
          component_implements~,
          features~,
        )
      }
    }
    Some(("component-test", sub)) => {
      let error_format_name = sub.values["error-format"][0]
      require_choice("--error-format", error_format_name, error_format_choices)
      @commands.run_component_script_cli(
        sub.values["file"][0],
        if error_format_name == "json" {
          Json
        } else {
          Text
        },
        use_jit=!(sub.flags.get("no-jit") is Some(true)),
        formbt=sub.flags.get("formbt") is Some(true),
        component_implements=sub.flags
          .get("component-implements")
          .unwrap_or(true),
        features~,
      )
    }
    Some(("explore", sub)) => {
      let selector = sub.values.get("func").map(values => values[0])
      let func_idx = selector.bind(text => {
        Some(@string.parse_int(text, radix=10)) catch {
          _ => None
        }
      })
      let actual_memory_max = if sub.values.get("memory-max") is Some([text]) {
        Some(@string.parse_uint(text).reinterpret_as_int()) catch {
          _ => {
            @logger.error(
              "invalid value for --memory-max: '\{text}' (expected 0 to 4294967295)",
            )
            @env.exit(2)
            None
          }
        }
      } else {
        None
      }
      let stages = sub.values.get("stage").unwrap_or([])
      for stage in stages {
        require_choice("--stage", stage, stage_choices)
      }
      let target_name = sub.values["target"][0]
      require_choice("--target", target_name, target_choices)
      @commands.run_explore(
        sub.values["file"][0],
        func_idx,
        @options.DEFAULT_OPT_LEVEL,
        stages,
        html_output=sub.flags.get("html") is Some(true),
        debug=sub.flags.get("logging") is Some(true),
        formbt=sub.flags.get("formbt") is Some(true),
        target_name~,
        invoke=match sub.values.get("entry") {
          Some([name]) => Some(name)
          _ => sub.values.get("invoke").map(values => values[0])
        },
        func_name=if func_idx is None { selector } else { None },
        output=sub.values.get("output").map(values => values[0]),
        closed_store=!(sub.flags.get("open-store") is Some(true)),
        enable_cancellation=sub.flags.get("enable-cancellation") is Some(true),
        nan_canonicalization=sub.flags.get("nan-canonicalization") is Some(true),
        actual_memory_max~,
        features~,
      )
    }
    Some(("settings", _)) => @commands.run_settings()
    Some(("config", sub)) => {
      let action = sub.values["action"][0]
      require_choice("action", action, config_action_choices)
      @commands.run_config(action)
    }
    Some((name, _)) => abort("invalid argparse matches for \{name}")
    None => abort("argparse omitted the required subcommand")
  }
  if exclusive_input {
    @host_io.release_exclusive_input(0)
  }
  if status != 0 {
    @env.exit(status)
  }
}
