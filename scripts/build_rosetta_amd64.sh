#!/bin/sh
set -eu

# Build both x86_64 CLIs with the installed SDK and Apple's cross compiler.
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

cat > "$work/clang-x86_64" <<'CC'
#!/bin/sh
exec clang -arch x86_64 "$@"
CC
chmod +x "$work/clang-x86_64"
export MOON_CC="$work/clang-x86_64"
export MOON_AR=/usr/bin/ar

for name in wasmoon wasmoon-tools; do
  moon install "./modules/wasmoon/cmd/$name" --target-dir "${TARGET_DIR:-$work/build}" --bin "$work/bin"
  mv -f "$work/bin/$name" "./$name-x86_64"
done
