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
git clone https://github.com/user/wasmoon.git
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
moon fmt && moon info && moon check --target native

# Run tests
moon test

# Build and install
./install.sh
```

With git hooks enabled (`core.hooksPath=.githooks`), `git commit` runs:

- `moon fmt`
- `moon info`
- `moon check --target native`

## Project Structure

The target-portable binary parser lives in `modules/wasm_core/parser`; the
native runtime and command-line packages live under `modules/wasmoon`:

```
wasmoon/
├── cmd/wasmoon/    # wasmoon CLI entry point
├── cmd/wasmoon-tools/ # wasmoon-tools CLI entry point
├── wat/            # WAT parser
├── wast/           # WAST parser
├── validator/      # Module validation
├── runtime/        # Runtime structures
├── executor/       # Interpreter
├── ir/             # SSA-based IR
├── vcode/          # VCode and register allocation
│   ├── abi/        # ABI definitions
│   ├── instr/      # VCode instructions
│   └── lower/      # IR to VCode lowering
├── jit/            # Machine code emission
├── wasi/           # WASI implementation
├── testsuite/      # Tests
└── docs/           # Documentation
```

## Testing

### MoonBit Tests

```bash
# Run all tests
moon test

# Run specific package tests
moon test -p testsuite -f i32_test.mbt

# Update snapshots (use sparingly)
moon test -p <package> -f <file> --update
```

### WAST Tests

```bash
# Run single WAST file
./wasmoon test tests/upstream/core-spec/i32.wast

# Run all WAST tests
moonx scripts/run_all_wast.mbtx

# Run without JIT
./wasmoon test --no-jit tests/upstream/core-spec/i32.wast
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
  compare_jit_interp(
    #|(module
    #|(func (export "test") (result i32)
    #|  i32.const 42))
  )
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

`explore` calls the same validated module compiler as a fresh `run`. A
`JitDiagnosticsObserver` receives MilkIR before and after optimization, target
VCode, allocated VCode, and the unlinked object from the actual emission.
Ordinary compilation skips diagnostic rendering. Both paths use
`VCODE_REGALLOC_VALIDATION` for internal verification.

To reproduce a run, use the same input, host, `--invoke` export (usually
`_start`), and `--formbt` setting. Use `--open-store` for the main module
when the run includes preloads. If a preload supplies memory 0 with a
lower maximum than the declared import limit, also pass that maximum in
pages via `--memory-max`. See the [CLI options](cli.md#explore-compilation)
for embedding policies. The function filter applies to diagnostics only, so
the compiler can plan cross-function optimizations such as AArch64 countdown
calls before emitting a selected caller.

```bash
# View MilkIR
./wasmoon explore test.wat --stage milkir

# View every native compiler boundary
./wasmoon explore test.wat \
  --stage milkir --stage opt-milkir --stage vcode \
  --stage allocated-vcode --stage code-object --stage mc

# View unlinked machine code
./wasmoon explore test.wat --stage mc

# Compare JIT vs interpreter
./wasmoon test test.wast          # JIT mode
./wasmoon test --no-jit test.wast # Interpreter mode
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
type! MyError String

// Throw errors
fn may_fail() -> Int raise MyError {
  raise MyError("something went wrong")
}

// Handle errors
try { may_fail() } catch { MyError(msg) => println(msg) }

// Ignore errors
try! may_fail() |> ignore
```

## Git Workflow

1. Create a feature branch: `git checkout -b feat/my-feature`
2. Make changes and test
3. Format and update interfaces: `moon info && moon fmt`
4. Commit with conventional message: `feat: add new feature`
5. Push and create PR

### Commit Message Format

```
<type>: <description>

[optional body]

[optional footer]
```

Types: `feat`, `fix`, `refactor`, `docs`, `test`, `chore`

## Adding New Instructions

1. Add instruction to `ir/inst.mbt`
2. Add lowering in `vcode/lower/lower.mbt`
3. Add machine code emission in `vcode/lower/codegen.mbt`
4. Add interpreter support in `executor/`
5. Add tests in `testsuite/`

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
