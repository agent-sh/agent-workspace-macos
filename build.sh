#!/bin/bash
# Builds agent-workspace-macos (single binary) with swiftc; no packages.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
swiftc -O -swift-version 5 -import-objc-header Sources/VirtualDisplay.h Sources/*.swift -o build/agent-workspace-macos
echo "built build/agent-workspace-macos"
