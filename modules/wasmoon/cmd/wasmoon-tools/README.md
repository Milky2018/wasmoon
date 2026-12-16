# `wasmoon-tools` CLI Reference and Cram Tests

Executable CLI specification for `Milky2018/wasmoon/cmd/wasmoon-tools`.
From `modules/wasmoon`, run:

```sh
mooncram test cmd/wasmoon-tools --target native
```

## Subcommands and feature help

Running `wasmoon-tools` with no arguments prints the top-level command summary; unknown subcommands or conflicting feature flags write diagnostics to `stderr` and exit with `2`:

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon-tools
Usage: wasmoon-tools <command>

WebAssembly Utility Tools

Commands:
  json-from-wast  Convert component WAST to a self-contained component-test JSON script
  validate        Validate a WebAssembly module
  wit             Parse and resolve WIT packages and print as normalized text/JSON
  wasm2wat        Convert WASM binary to WAT text format
  wat2wasm        Convert WAT text to WASM binary format
  help            Print help for the subcommand(s).

Options:
  -h, --help  Show help information.
"" (escaped)

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools run -S help
@STDOUT (empty)
@STDERR
error: unexpected argument '-S' found

Usage: wasmoon-tools <command>

WebAssembly Utility Tools

Commands:
  json-from-wast  Convert component WAST to a self-contained component-test JSON script
  validate        Validate a WebAssembly module
  wit             Parse and resolve WIT packages and print as normalized text/JSON
  wasm2wat        Convert WASM binary to WAT text format
  wat2wasm        Convert WAT text to WASM binary format
  help            Print help for the subcommand(s).

Options:
  -h, --help  Show help information.
"" (escaped)
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools validate -W gc=y,reference-types=n testdata/add.wat
@STDOUT (empty)
@STDERR
Error: conflicting WebAssembly features
  gc=y requires function-references=y
  function-references=y requires reference-types=y
  reference-types=n was explicitly specified
help: remove reference-types=n or disable gc
[2]
```

## `wat2wasm` and `wasm2wat`

Convert Core and Component WAT text into binary `.wasm` modules and render binary modules back to normalized WAT:

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wat2wasm testdata/add.wat -o testdata/add.wasm
Wrote 41 bytes to testdata/add.wasm

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wasm2wat testdata/add.wasm
@STDOUT
(module
  (type (;0;) (func (param i32) (param i32) (result i32)))
  (export "add" (func 0))
  (func (;0;) (type 0) (param i32) (param i32) (result i32)
    local.get 0
    local.get 1
    i32.add
  )
)
"" (escaped)
@STDERR (empty)

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wat2wasm testdata/empty_component.wat -o testdata/empty_component.wasm
Wrote 8 bytes to testdata/empty_component.wasm
```

Component text conversion rejects Core `-W` feature flags with exit code `2`, disabled Core features fail validation with `1`, and `wasm2wat` errors write exclusively to `stderr` without polluting `stdout`:

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wat2wasm -W gc=n testdata/empty_component.wat -o testdata/empty_component.wasm
@STDOUT (empty)
@STDERR
Error: -W requires Core WAT
[2]

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wat2wasm -W gc=n testdata/gc_struct.wat -o testdata/add.wasm
@STDOUT (empty)
@STDERR
Error: module 'testdata/gc_struct.wat': requires disabled feature 'gc'
  --> type[0]: struct
help: enable it with -W gc=y and remove conflicting settings
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wasm2wat testdata/add.wat
@STDOUT (empty)
@STDERR
Error: parsing WASM: invalid magic number (expected \00asm, file may not be a valid WebAssembly module)
[1]
```

## `validate`

Validate Core `.wat` and `.wasm` inputs under the default or restricted feature set:

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon-tools validate testdata/add.wat
testdata/add.wat: valid

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools validate testdata/add.wasm
testdata/add.wasm: valid

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools validate testdata/gc_struct.wat
testdata/gc_struct.wat: valid

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools validate -W gc=n testdata/gc_struct.wat
testdata/gc_struct.wat: invalid
requires disabled feature 'gc'
  --> type[0]: struct
help: enable it with -W gc=y and remove conflicting settings
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools validate testdata/bad_type.wat
testdata/bad_type.wat: invalid
validation error: type mismatch: Expected I32, got F64
  in function: func[0]
[1]
```

## `wit`

Parse, normalize, resolve `deps/`, emit JSON or Component WAT/WASM, and importize worlds:

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wit testdata/greeter.wit
package demo:greeter@0.1.0;

interface greet {
  hello: func(name: string) -> string;
}

world app {
  export greet;
}
"" (escaped)

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wit testdata/greeter.wit | moonx Milky2018/wasmoon/cmd/wasmoon-tools wit -
package demo:greeter@0.1.0;

interface greet {
  hello: func(name: string) -> string;
}

world app {
  export greet;
}
"" (escaped)

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wit testdata/greeter.wit --json
{"name":"demo:greeter","version":"0.1.0","nested":[],"items":[{"kind":"interface","name":"greet","items":[{"kind":"func","name":"hello"}]},{"kind":"world","name":"app","items":[{"kind":"export","path":"greet"}]}]}

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wit testdata/wit_pkg
package demo:app@0.1.0;

world service {
  import demo:shared/types@1.0.0;
  use demo:shared/types@1.0.0.{user-id};

  export current-user: func() -> user-id;
}

package demo:shared@1.0.0 {
  interface types {
    type user-id = u64;
  }
}
"" (escaped)

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wit testdata/greeter.wit --wat
(component
  (type (;0;) (component
  (type (instance
  (type (func (param "name" string) (result string)))
  (export "hello" (func (type 0)))
))
  (export "demo:greeter/greet@0.1.0" (instance (type 0)))
))
  (export "greet" (type 0))
  (type (;2;) (component
  (type (component
  (type (instance
  (type (func (param "name" string) (result string)))
  (export "hello" (func (type 0)))
))
  (export "demo:greeter/greet@0.1.0" (instance (type 0)))
))
  (export "demo:greeter/app@0.1.0" (component (type 0)))
))
  (export "app" (type 2))
)
"" (escaped)

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wit testdata/greeter.wit --importize-world app
package demo:greeter@0.1.0;

interface greet {
  hello: func(name: string) -> string;
}

world app-importized {
  import greet;
}
"" (escaped)

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wit testdata/greeter.wit --wasm -o testdata/greeter_wit.wasm
@STDOUT (empty)
@STDERR (empty)

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wit testdata/greeter_wit.wasm
package demo:greeter@0.1.0;

interface greet {
  hello: func(name: string) -> string;
}

world app {
  export greet;
}
"" (escaped)

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wit testdata/greeter_wit.wasm --importize --importize-out-world-name host-app
package demo:greeter@0.1.0;

interface greet {
  hello: func(name: string) -> string;
}

world host-app {
  import greet;
}
"" (escaped)
```

Invalid `wit` flag combinations fail cleanly on `stderr` with exit code `1`:

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wit testdata/greeter.wit --json --wat
@STDOUT (empty)
@STDERR
Error: at most one of --json/--wasm/--wat can be specified
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wit testdata/greeter.wit --wasm
@STDOUT (empty)
@STDERR
Error: --wasm requires -o/--output
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wit testdata/greeter.wit --importize
@STDOUT (empty)
@STDERR
Error: use --importize-world with a WIT package input
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools wit testdata/greeter_wit.wasm --importize-world app
@STDOUT (empty)
@STDERR
Error: use --importize (not --importize-world) with a component .wasm input
[1]
```

## `json-from-wast`

Export a component `.wast` script into a self-contained JSON test bundle:

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon-tools json-from-wast testdata/inc_component.wast
{
  "commands": [
    {
      "type": "component",
      "wat": "(component (core module $m (func (export \"inc\") (param i32) (result i32) local.get 0 i32.const 1 i32.add)) (core instance $i (instantiate $m)) (func (export \"inc\") (param \"x\" u32) (result u32) (canon lift (core func $i \"inc\"))))"
    },
    {
      "type": "assert_return",
      "field": "inc",
      "args": [
        {
          "type": "u32",
          "value": "41"
        }
      ],
      "expected": [
        {
          "type": "u32",
          "value": "42"
        }
      ]
    }
  ]
}

$ moonx Milky2018/wasmoon/cmd/wasmoon-tools json-from-wast testdata/unparseable.wast
@STDOUT (empty)
@STDERR
Error: parse error: unterminated list
[1]
```
