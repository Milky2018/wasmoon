name = "Milky2018/wasmoon_jit"

version = "0.20.0"

readme = "README.mbt.md"

repository = "https://github.com/Milky2018/wasmoon.git"

license = "Apache-2.0"

keywords = [ "wasm", "jit", "runtime", "native" ]

description = "Wasmoon-specific JIT integration and native runtime glue"

import {
  "Milky2018/wasmoon_runtime@0.20.0",
  "moonbitlang/x@0.5.9",
  "Milky2018/wasm_core@0.20.0",
  "Milky2018/wasm_milkir@0.20.0",
  "Milky2018/milkir@0.20.0",
  "Milky2018/vcode@0.20.0",
  "Milky2018/vcode_regalloc@0.20.0",
  "Milky2018/aarch64_target@0.20.0",
  "Milky2018/x64_target@0.20.0",
}

preferred_target = "native"

supported_targets = "native"
