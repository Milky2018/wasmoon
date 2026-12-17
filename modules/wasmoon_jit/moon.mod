name = "Milky2018/wasmoon_jit"

version = "0.24.0"

readme = "README.mbt.md"

repository = "https://github.com/Milky2018/wasmoon.git"

license = "Apache-2.0"

keywords = [ "wasm", "jit", "compiler", "native" ]

description = "Standalone WebAssembly JIT compiler, artifact installer, and native C execution runtime"

import {
  "Milky2018/sha256@0.1.0",
  "Milky2018/wasmoon_compiler@0.24.0",
  "Milky2018/wasm_core@0.24.0",
  "Milky2018/milkir@0.24.0",
}

preferred_target = "native"

supported_targets = "native"
