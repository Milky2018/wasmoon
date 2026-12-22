# Examples

This directory contains runnable WebAssembly usage examples and benchmark workloads.
Owned regression suites live under [Core](../tests/core/README.md) and [WASI](../tests/wasi/p1/README.md).

## Running Examples

### Basic Examples

```bash
# Simple addition (no WASI required)
./wasmoon run examples/add.wat --invoke add --arg 5 --arg 3

# Hello world with WASI
./wasmoon run examples/hello_wasi.wat
```

### File I/O Examples

Use an empty scratch directory. The guest requests `FD_WRITE` on creation
and `FD_READ` when reopening the file.

```bash
scratch=$(mktemp -d)
./wasmoon run examples/wasi_file_io.wat --dir "$scratch"
```

### Benchmark

```bash
# CPU-intensive benchmark (~10 seconds)
./wasmoon run examples/benchmark.wat
```

### Component Model Examples

See the [component WAST examples](component-model/README.md).

### Algorithm Corpus Benchmark

See [how to run the benchmark](../docs/compile-metrics.md#algorithm-corpus-benchmark).

`examples/algorithms/` contains benchmark workloads imported from
https://github.com/jedisct1/webassembly-benchmarks under the ISC License. See
`examples/algorithms/UPSTREAM.md` and `examples/algorithms/LICENSE`.

## Example Descriptions

| File | Description |
|------|-------------|
| `add.wat` | Simple addition function, no WASI |
| `hello_wasi.wat` | Print "Hello, WASI!" using WASI fd_write |
| `benchmark.wat` | CPU-intensive Fibonacci benchmark (~10 seconds) |
| `wasi_file_io.wat` | Full file I/O test: create, write, read, close |

## Generated Files

- `test_output.txt` - Created by `wasi_file_io.wat`, contains "Hello from WebAssembly!"
