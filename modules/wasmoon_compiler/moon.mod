name = "Milky2018/wasmoon_compiler"

version = "0.27.0"

readme = "README.mbt.md"

repository = "https://github.com/Milky2018/wasmoon.git"

license = "Apache-2.0"

keywords = [ "wasm", "compiler", "x64", "aarch64" ]

description = "Portable WebAssembly compiler and offline compilation explorer for x64 and AArch64"

import {
  "Milky2018/sha256@0.1.0",
  "Milky2018/wasm_core@0.27.0",
  "Milky2018/milkir@0.27.0",
  "Milky2018/aarch64_target@0.27.0",
  "Milky2018/x64_target@0.27.0",
}

preferred_target = "wasm-gc"

supported_targets = "all"
