# Development Guide

Guide for developing and contributing to wasmoon.

## Prerequisites

- [MoonBit](https://www.moonbitlang.com/) toolchain
- Git
- lldb (for debugging)

Use `moonx` from the MoonBit toolchain to run repository scripts.

## Setup

```bash
# Clone the repository
git clone https://github.com/Milky2018/wasmoon.git
cd wasmoon

# Set up git hooks
chmod +x .githooks/pre-commit
git config core.hooksPath .githooks

# Install the local CLIs
./install.sh
```

## Development Commands

| Command | Description |
|---------|-------------|
| `moon check` | Type-check and lint |
| `moon test` | Run all tests |
| `moon fmt` | Format code |
| `moon info` | Update .mbti interface files |
| `moon build` | Build the project |

### Standard Workflow

```bash
# Before committing
moon info && moon fmt && moon check --warn-list +73 --deny-warn

# Run tests
moon test

# Build and install
./install.sh
```

With git hooks enabled (`core.hooksPath=.githooks`), `git commit` runs:

- `moon fmt`
- `moon info`
- `moon check --target native --warn-list +73 --deny-warn`

## Project Structure

Use the [module inventory](../modules/README.md) and [architecture](architecture.md)
for package responsibilities. The CLIs live under `modules/wasmoon/cmd`.
Review [support claims and release evidence](support.md#review-with-the-change)
when changing a public API, default, target, artifact or test profile.

## Testing

### MoonBit Tests

```bash
# Run all tests
moon test

# Run specific package tests
moon test modules/wasmoon/testsuite/i32_wbtest.mbt

# Update snapshots (use sparingly)
moon test -p <package> -f <file> --update
```

### WAST Tests

```bash
# Run single WAST file
./wasmoon test tests/upstream/core-spec/i32.wast

# Run the Core suite recursively
moonx scripts/run_all_wast.mbtx --rec

# Run without JIT
./wasmoon test --engine interp tests/upstream/core-spec/i32.wast
```

### Writing Tests

Use `inspect` for snapshot testing:

```moonbit
test "my_test" {
  let result = my_function()
  inspect(result, content="expected output")
}
```

Use `compare_jit_interp()` for JIT regression tests:

```moonbit
test "jit_regression" {
  let result = compare_jit_interp(
    #|(module
    #|  (func (export "test") (result i32)
    #|    i32.const 42))
    ,
    "test",
    [],
  )
  assert_true(result.matched())
}
```

## Debugging

### Using lldb

```bash
lldb -- ./wasmoon test path/to/test.wast
(lldb) run
(lldb) bt           # Stack trace
(lldb) frame info   # Current frame
(lldb) register read
```

### Exploring Compilation Stages

`explore` and `run --engine eager --explore-output FILE` use the same validated JIT
compiler. The latter captures a live compilation even when a matching cache
entry exists. For offline inspection use `explore --entry EXPORT` with the
same host and `--formbt` setting. See the [CLI options](cli.md#explore-compilation)
for reproducing preload effects and other embedding policies.

`JitDiagnosticsObserver` selects a function and the snapshots to render.
The compiler plans cross-function optimizations before filtering reports.
The native observer receives the actual unlinked object, so assembly and
hex dumps reflect the same emission. Ordinary compilation skips diagnostic
rendering. Both paths honor `VCODE_REGALLOC_VALIDATION`.

```bash
# View MilkIR
./wasmoon explore test.wat --stage milkir

# View native compiler boundaries and the built-in disassembly
./wasmoon explore test.wat \
  --stage milkir --stage opt-milkir --stage vcode \
  --stage allocated-vcode --stage code-object --stage asm --stage mc

# View unlinked machine code
./wasmoon explore test.wat --stage mc

# Compare JIT vs interpreter
./wasmoon test test.wast          # JIT mode
./wasmoon test --engine interp test.wast # Interpreter mode
```

## Code Style

### Block Style

MoonBit code is organized in blocks separated by `///|`:

```moonbit
///|
fn function_one() -> Unit {
  // ...
}

///|
fn function_two() -> Unit {
  // ...
}
```

### Naming Conventions

- Functions: `snake_case`
- Types: `PascalCase`
- Constants: `SCREAMING_SNAKE_CASE`
- Enum constructors: `PascalCase`

### Error Handling

```moonbit
// Define errors
suberror MyError {
  MyError(String)
}

// Throw errors
fn may_fail() -> Int raise MyError {
  raise MyError("something went wrong")
}

// Handle errors
try {
  may_fail() |> ignore
} catch {
  MyError(msg) => println(msg)
}
```

## Git Workflow

1. Create a feature branch: `git checkout -b feat/my-feature`
2. Make changes and test
3. Format and update interfaces: `moon info && moon fmt`
4. Commit with conventional message: `feat: add new feature`
5. Push and create PR

### Commit Message Format

```
<type>[(<scope>)]: <description>

[optional body]

[optional footer]
```

Types: `feat`, `fix`, `perf`, `refactor`, `docs`, `test`, `chore`

The scope is optional. For example, use `perf(tiered)` for a tiering performance change.

## Adding New Instructions

Follow the [execution paths](architecture.md#execution-paths) from
`modules/wasm_core` parsing and validation through `modules/wasmoon/executor`
and `modules/wasmoon_compiler/wasm_milkir`. Keep generic backend changes in
`modules/milkir` and exercise both engines in `modules/wasmoon/testsuite`.

## Common Issues

### Exit Code 134

Usually indicates a crash. Debug with lldb:
```bash
lldb -- ./wasmoon test failing_test.wast
```

### Snapshot Mismatch

Don't blindly update snapshots. Investigate the cause:
```bash
moon test -p <package> -f <file>
# Check the diff, understand the change
# Only then update if correct:
moon test -p <package> -f <file> --update
```

### Register Allocation Failures

Check that all virtual registers have proper definitions and uses. Enable VCode dumping:
```bash
./wasmoon explore test.wat --stage vcode
```
