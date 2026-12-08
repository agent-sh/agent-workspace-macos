#!/bin/bash
# Builds agent-workspace-macos (single binary) with swiftc; no packages.
#   ./build.sh              native build: build/agent-workspace-macos
#   ./build.sh --universal  arm64 + x86_64 for macOS 14 and later, joined with lipo
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
flags=(-O -swift-version 5 -import-objc-header Sources/VirtualDisplay.h)
if [ "${1:-}" = "--universal" ]; then
  min="${MACOS_MIN:-14.0}"
  for arch in arm64 x86_64; do
    swiftc "${flags[@]}" -target "$arch-apple-macos$min" Sources/*.swift -o "build/agent-workspace-macos-$arch"
  done
  lipo -create build/agent-workspace-macos-arm64 build/agent-workspace-macos-x86_64 -output build/agent-workspace-macos
  rm build/agent-workspace-macos-arm64 build/agent-workspace-macos-x86_64
  lipo -info build/agent-workspace-macos
else
  swiftc "${flags[@]}" Sources/*.swift -o build/agent-workspace-macos
fi
echo "built build/agent-workspace-macos"
