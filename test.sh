#!/bin/zsh
# 编译并运行 macOS Core 单元测试（无需 Xcode，仅依赖 CommandLineTools）
set -euo pipefail
cd "$(dirname "$0")"

mkdir -p build
TEST_BIN="build/MonitorSwitchTests"

swiftc -Onone -swift-version 5 \
  -target arm64-apple-macos13.0 \
  macos/Sources/Core/*.swift \
  macos/Tests/*.swift \
  -o "$TEST_BIN"

"$TEST_BIN"
