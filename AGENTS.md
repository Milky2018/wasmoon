# Repository Guidelines

## Project

Wasmoon is a WebAssembly runtime written in MoonBit. See the
[architecture overview](docs/architecture.md) for execution paths and module
responsibilities. Each module declares its dependencies in `moon.mod` and
each package declares its imports in `moon.pkg`.

## Development

Preserve existing public imports when moving implementations. Generate
`.mbti` files with `moon info` and never edit them manually.

Develop on descriptively named feature or fix branches and merge through pull
requests after review and CI pass.

Run these checks before pushing code changes.

```bash
moon info
moon fmt
moon check --warn-list +73 --deny-warn
moon test
```

Run regression tests relevant to the change. For documentation-only changes,
review the diff and check formatting and links.

Keep changes focused and preserve unrelated work. Use English for commits,
code comments, documentation, issues, and PR text. Report changes, validation
results, and delivery status at handoff.

Track bugs, tasks, and follow-ups in
[GitHub Issues](https://github.com/Milky2018/wasmoon/issues). The
[legacy Markdown records](https://github.com/Milky2018/wasmoon/tree/35b1d7930daa268d17d7438604fdde44829f2e37/issues)
are preserved in Git history. Cite the legacy ID when filing a follow-up.

## Testing

- Prefer `inspect`; do not use `println` in tests or batch `moon test --update`.
- Use `compare_jit_interp(wat_string)` for JIT/interpreter regressions.

Use these commands to install the CLIs and run the upstream suites and benchmarks.

```bash
./install.sh
moonx scripts/run_all_wast.mbtx --rec
moonx scripts/benchmark_algorithms_parity.mbtx  # Cold Wasmoon Tiered vs cold Wasmtime
```

Keep one-off performance experiments outside the repository, including their
scripts, inputs, profiles, logs and reports. Summarize findings in the relevant
issue or pull request.

For the Algorithm Corpus Benchmark, run each workload once per engine with a fresh,
isolated cache. Use `--engine tiered` for Wasmoon and disable Wasmtime parallel
compilation with `-C parallel-compilation=n`. The benchmark runner enforces
these settings. Do not override them when comparing workloads.
