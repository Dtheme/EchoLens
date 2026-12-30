#!/usr/bin/env bash
# Build three independent macOS examples. Use ad hoc signing unless a release identity is supplied.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
examples="$root/Examples/Plugins"
work="$root/build/quick-actions"
out="$work/Plugins"
case "${1:-}" in
  "") archs=("$(uname -m)") ;;
  --universal) archs=(arm64 x86_64) ;;
  *) echo "Usage: Scripts/build_demo_plugins.sh [--universal]" >&2; exit 2 ;;
esac
for tool in swift swiftc go cargo codesign lipo; do
  command -v "$tool" >/dev/null || { echo "Missing tool: $tool" >&2; exit 1; }
done

mkdir -p "$out"
stage="$(mktemp -d "$work/.demo-plugins.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
for example in SwiftTime GoBrowser RustTools; do
  mkdir "$stage/$example"
  cp "$examples/$example/plugin.json" "$stage/$example/"
done

for arch in "${archs[@]}"; do
  case "$arch" in
    arm64) go_arch=arm64; rust_target=aarch64-apple-darwin ;;
    x86_64) go_arch=amd64; rust_target=x86_64-apple-darwin ;;
    *) echo "Unsupported architecture: $arch" >&2; exit 1 ;;
  esac
  swiftc -O -target "$arch-apple-macosx26.0" "$examples/SwiftTime/main.swift" -o "$stage/SwiftTime/$arch"
  CGO_ENABLED=0 GOOS=darwin GOARCH="$go_arch" go build -trimpath -o "$stage/GoBrowser/$arch" "$examples/GoBrowser/main.go"
  cargo build --release --locked --manifest-path "$examples/RustTools/Cargo.toml" \
    --target "$rust_target" --target-dir "$work/RustTools"
  cp "$work/RustTools/$rust_target/release/echolens-tools" "$stage/RustTools/$arch"
done

for example in SwiftTime GoBrowser RustTools; do
  binary="$stage/$example/plugin"
  if [[ ${#archs[@]} == 2 ]]; then
    lipo -create "$stage/$example/arm64" "$stage/$example/x86_64" -output "$binary"
  else
    mv "$stage/$example/${archs[0]}" "$binary"
  fi
  if [[ -n "${ECHO_LENS_PLUGIN_SIGN_IDENTITY:-}" ]]; then
    identifier="$(plutil -extract id raw "$stage/$example/plugin.json")"
    codesign --force --sign "$ECHO_LENS_PLUGIN_SIGN_IDENTITY" --identifier "$identifier" \
      --options runtime --timestamp "$binary"
    codesign -dvv "$binary" 2>&1 | grep '^Authority=Developer ID Application:' >/dev/null
  else
    codesign --force --sign - --options runtime "$binary"
  fi
  codesign --verify --strict --all-architectures "$binary"
  for arch in "${archs[@]}"; do lipo "$binary" -verify_arch "$arch"; done
  mkdir -p "$out/$example"
  mv -f "$stage/$example/plugin.json" "$stage/$example/plugin" "$out/$example/"
  echo "Built $out/$example"
done

swift "$root/Scripts/package_plugin.swift" "$work/ELPK" "$out/SwiftTime" "$out/GoBrowser" "$out/RustTools"
