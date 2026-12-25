# `wasmoon` Core Execution, WAST, and Disassembly Cram Tests

End-to-end cram coverage for `wasmoon test`, `wasmoon disasm`, and `wasmoon run` across both JIT and interpreter (`--engine interp`) modes.

## WAST runner (`wasmoon test`)

Passing scripts exit with `0`; failed assertions and parse/validation errors exit with `1` (the `.wast` extension selects the WAST script parser rather than single-module WAT):

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon test testdata/passing.wast
Running WAST script: testdata/passing.wast
Engine: tiered
==================================================

Results:
  Passed:  1
  Failed:  0
  Skipped: 0
==================================================

$ moonx Milky2018/wasmoon/cmd/wasmoon test testdata/passing.wast --engine eager
Running WAST script: testdata/passing.wast
Engine: eager
==================================================

Results:
  Passed:  1
  Failed:  0
  Skipped: 0
==================================================

$ moonx Milky2018/wasmoon/cmd/wasmoon test testdata/passing.wast --engine interp
Running WAST script: testdata/passing.wast
Engine: interp
==================================================

Results:
  Passed:  1
  Failed:  0
  Skipped: 0
==================================================

$ moonx Milky2018/wasmoon/cmd/wasmoon test testdata/failing.wast
Running WAST script: testdata/failing.wast
Engine: tiered
==================================================

Results:
  Passed:  0
  Failed:  1
  Skipped: 0

Failures:
  - line 2: assert_return (one): result[0] mismatch: expected I32(2), got I32(1)
==================================================
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon test testdata/unparseable.wast
@STDOUT (empty)
@STDERR
Error: parsing WAST: at 2:1: unexpected token: expected ')', got {token: Eof, span:{start_line: 2, start_column: 1, end_line: 2, end_column: 1}, raw: ""}
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon test testdata/wrong-type.wast
@STDOUT (empty)
@STDERR
Error: parsing WAST: at 2:32: type 0 is not a function type
[1]
```

## Disassembler (`wasmoon disasm`)

Render valid modules to WAT text and reject malformed type indices without partial `stdout`:

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon disasm testdata/add.wat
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

$ moonx Milky2018/wasmoon/cmd/wasmoon disasm testdata/wrong-type.wat
@STDOUT (empty)
@STDERR
Error: parse wat file error: at 3:32: type 0 is not a function type
[1]
```

## Preloads, WASI Preview 1, and feature policy in `wasmoon run`

With `-S cli=n`, a user-supplied `--preload` can satisfy `wasi_snapshot_preview1` imports; with `cli=y` (default), a `proc_exit` in a preload start function terminates with the guest status:

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon run -S cli=n --preload wasi_snapshot_preview1=testdata/provider.wat testdata/consumer.wat
42

$ moonx Milky2018/wasmoon/cmd/wasmoon run --engine interp -S cli=n --preload wasi_snapshot_preview1=testdata/provider.wat testdata/consumer.wat
42

$ moonx Milky2018/wasmoon/cmd/wasmoon run --preload lib=testdata/start_exit7.wat testdata/add.wat
[7]

$ moonx Milky2018/wasmoon/cmd/wasmoon run --engine interp --preload lib=testdata/start_exit7.wat testdata/add.wat
[7]
```

Every preload and the main module are validated before any preload initializer runs, so a later validation or continuation-storage error exits with `1` instead of executing `start_exit7.wat` (`7`):

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon run --preload lib=testdata/start_exit7.wat -W stack-switching testdata/unsupported_storage.wat
@STDOUT (empty)
@STDERR
Error: module 'testdata/unsupported_storage.wat': Stack switching feature not compatible with GC storage
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon run --engine interp --preload lib=testdata/start_exit7.wat -W stack-switching testdata/unsupported_storage.wat
@STDOUT (empty)
@STDERR
Error: module 'testdata/unsupported_storage.wat': Stack switching feature not compatible with GC storage
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon run --preload lib=testdata/start_exit7.wat -W stack-switching --preload later=testdata/unsupported_storage.wat testdata/add.wat
@STDOUT (empty)
@STDERR
Error: preload 'later' (testdata/unsupported_storage.wat): Stack switching feature not compatible with GC storage
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon run --engine interp --preload lib=testdata/start_exit7.wat -W stack-switching --preload later=testdata/unsupported_storage.wat testdata/add.wat
@STDOUT (empty)
@STDERR
Error: preload 'later' (testdata/unsupported_storage.wat): Stack switching feature not compatible with GC storage
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon run --preload lib=testdata/start_exit7.wat -W gc=n testdata/restricted.wat
@STDOUT (empty)
@STDERR
Error: module 'testdata/restricted.wat': requires disabled feature 'gc'
  --> type[0]: struct
help: enable it with -W gc=y and remove conflicting settings
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon run --engine interp --preload lib=testdata/start_exit7.wat -W gc=n testdata/restricted.wat
@STDOUT (empty)
@STDERR
Error: module 'testdata/restricted.wat': requires disabled feature 'gc'
  --> type[0]: struct
help: enable it with -W gc=y and remove conflicting settings
[1]
```

Host stream inheritance, WASI host disabling, unlinked `spectest` imports, UTF-8 guest arguments, and typed/indirect/bulk table invocations behave identically across JIT and interpreter execution:

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon run testdata/wasi_exit.wat
[7]

$ moonx Milky2018/wasmoon/cmd/wasmoon run testdata/wasi_exit.wat --engine interp
[7]

$ moonx Milky2018/wasmoon/cmd/wasmoon run -S cli=n testdata/wasi_exit.wat
@STDOUT (empty)
@STDERR
Error: instantiating module: unknown import: wasi_snapshot_preview1.proc_exit
help: enable the Preview 1 host with -S cli=y or supply the import with --preload
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon run -S cli=n testdata/wasi_exit.wat --engine interp
@STDOUT (empty)
@STDERR
Error: instantiating module: unknown import: wasi_snapshot_preview1.proc_exit
help: enable the Preview 1 host with -S cli=y or supply the import with --preload
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon run testdata/isolated.wat
@STDOUT (empty)
@STDERR
Error: instantiating module: unknown import: spectest.print
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon run testdata/isolated.wat --engine interp
@STDOUT (empty)
@STDERR
Error: instantiating module: unknown import: spectest.print
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon run testdata/hello_wasi.wat
Hello, WASI!

$ moonx Milky2018/wasmoon/cmd/wasmoon run -S inherit-stdout=n testdata/hello_wasi.wat
@STDOUT (empty)
@STDERR (empty)

$ moonx Milky2018/wasmoon/cmd/wasmoon run -S inherit-stdout=n testdata/hello_wasi.wat --engine interp
@STDOUT (empty)
@STDERR (empty)

$ moonx Milky2018/wasmoon/cmd/wasmoon run -S cli=n testdata/add.wat --invoke add --arg 1 --arg 2
3

$ moonx Milky2018/wasmoon/cmd/wasmoon run -S cli=n testdata/add.wat --invoke add --arg 1 --arg 2 --engine interp
3

$ moonx Milky2018/wasmoon/cmd/wasmoon run testdata/unicode.wat -- 猫😀
@STDOUT (empty)
@STDERR (empty)

$ moonx Milky2018/wasmoon/cmd/wasmoon run testdata/unicode.wat --engine interp -- 猫😀
@STDOUT (empty)
@STDERR (empty)

$ moonx Milky2018/wasmoon/cmd/wasmoon run testdata/references.wat --invoke indirect
42

$ moonx Milky2018/wasmoon/cmd/wasmoon run testdata/references.wat --invoke indirect --engine interp
42

$ moonx Milky2018/wasmoon/cmd/wasmoon run testdata/references.wat --invoke reference
42

$ moonx Milky2018/wasmoon/cmd/wasmoon run testdata/references.wat --invoke reference --engine interp
42

$ moonx Milky2018/wasmoon/cmd/wasmoon run testdata/references.wat --invoke bulk
42

$ moonx Milky2018/wasmoon/cmd/wasmoon run testdata/references.wat --invoke bulk --engine interp
42
```

## Invalid GC and function-type modules

Invalid type references fail validation cleanly before execution:

```mooncram Milky2018/wasmoon
$ moonx Milky2018/wasmoon/cmd/wasmoon run testdata/struct.get-on-a-func-type.wat --invoke go
@STDOUT (empty)
@STDERR
Error: module 'testdata/struct.get-on-a-func-type.wat': validation error: type mismatch: type at index 0 is not a struct type
  in function: func[0]
  at instruction offset: 1
  instruction: StructGet(0, 0)
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon run testdata/array.get-on-a-func-type.wat --invoke go
@STDOUT (empty)
@STDERR
Error: module 'testdata/array.get-on-a-func-type.wat': validation error: type mismatch: type at index 0 is not an array type
  in function: func[0]
  at instruction offset: 2
  instruction: ArrayGet(0)
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon run testdata/type-index-out-of-range.wat --invoke go
@STDOUT (empty)
@STDERR
Error: module 'testdata/type-index-out-of-range.wat': validation error: unknown type: 99
  in function: func[0]
  at instruction offset: 1
  instruction: StructGet(99, 0)
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon run testdata/wrong-type.wat --invoke go
@STDOUT (empty)
@STDERR
Error: loading main module: parse wat file error: at 3:32: type 0 is not a function type
[1]

$ moonx Milky2018/wasmoon/cmd/wasmoon run testdata/wrong-type.wat --invoke go --engine interp
@STDOUT (empty)
@STDERR
Error: loading main module: parse wat file error: at 3:32: type 0 is not a function type
[1]
```

## Warm binary `.cwasm` cache reuse across Eager, `--formbt`, and Tiered

```mooncram Milky2018/wasmoon
$ WASMOON_JIT_CACHE_DIR=tmp moonx Milky2018/wasmoon/cmd/wasmoon run --engine eager -S cli=n ../wasmoon-tools/testdata/add.wasm --invoke add --arg 19 --arg 23
42

$ WASMOON_JIT_CACHE_DIR=tmp moonx Milky2018/wasmoon/cmd/wasmoon run --engine eager -D logging -S cli=n ../wasmoon-tools/testdata/add.wasm --invoke add --arg 19 --arg 23
@STDOUT
42
@STDERR
[DEBUG] Loading module: ../wasmoon-tools/testdata/add.wasm
[DEBUG] Engine: eager
\[DEBUG\] JIT: cache hit tmp/v[0-9]+-[0-9a-f]+\.cwasm (regex)
[DEBUG] Module loaded: 1 functions, 0 imports (skeleton cache hit)
[DEBUG] Module instantiated successfully
[DEBUG] Calling function: add

$ WASMOON_JIT_CACHE_DIR=tmp moonx Milky2018/wasmoon/cmd/wasmoon run --engine tiered -D logging -S cli=n ../wasmoon-tools/testdata/add.wasm --invoke add --arg 19 --arg 23
@STDOUT
42
@STDERR
[DEBUG] Loading module: ../wasmoon-tools/testdata/add.wasm
[DEBUG] Engine: tiered
\[DEBUG\] JIT: cache hit tmp/v[0-9]+-[0-9a-f]+\.cwasm (regex)
[DEBUG] Module loaded: 1 functions, 0 imports (skeleton cache hit)
[DEBUG] JIT: cache hit (tiered)
[DEBUG] Module instantiated successfully
[DEBUG] Calling function: add

$ WASMOON_JIT_CACHE_DIR=tmp moonx Milky2018/wasmoon/cmd/wasmoon run --engine eager --formbt -S cli=n ../wasmoon-tools/testdata/add.wasm --invoke add --arg 19 --arg 23
42

$ WASMOON_JIT_CACHE_DIR=tmp moonx Milky2018/wasmoon/cmd/wasmoon run --engine eager --formbt -D logging -S cli=n ../wasmoon-tools/testdata/add.wasm --invoke add --arg 19 --arg 23
@STDOUT
42
@STDERR
[DEBUG] Loading module: ../wasmoon-tools/testdata/add.wasm
[DEBUG] Engine: eager
\[DEBUG\] JIT: cache hit tmp/v[0-9]+-[0-9a-f]+\.cwasm (regex)
[DEBUG] Module loaded: 1 functions, 0 imports (skeleton cache hit)
[DEBUG] Module instantiated successfully
[DEBUG] Calling function: add

$ WASMOON_JIT_CACHE_DIR=tmp moonx Milky2018/wasmoon/cmd/wasmoon run --engine tiered --formbt -D logging -S cli=n ../wasmoon-tools/testdata/add.wasm --invoke add --arg 19 --arg 23
@STDOUT
42
@STDERR
[DEBUG] Loading module: ../wasmoon-tools/testdata/add.wasm
[DEBUG] Engine: tiered
\[DEBUG\] JIT: cache hit tmp/v[0-9]+-[0-9a-f]+\.cwasm (regex)
[DEBUG] Module loaded: 1 functions, 0 imports (skeleton cache hit)
[DEBUG] JIT: cache hit (tiered)
[DEBUG] Module instantiated successfully
[DEBUG] Calling function: add
```
