#!/bin/sh
set -eu

cd "$(dirname "$0")"
moon install ./modules/wasmoon/cmd/wasmoon --bin .
moon install ./modules/wasmoon/cmd/wasmoon-tools --bin .
