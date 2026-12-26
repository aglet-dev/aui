#!/bin/bash
# Builds the probe and its test windows into ./build. Changes nothing outside this folder,
# apart from the usual cargo and npm caches.
#
#   ./build.sh              probe, AppKit and SwiftUI test windows
#   ./build.sh --electron   the same, plus the Electron test window (needs Node 22.12+)
#   ./build.sh --bump       only a new version of AuiProbe.app, to see whether macOS keeps
#                           its permissions across an update
#
# AUI_SIGN_ID="Developer ID Application: ..." signs with that identity instead of ad hoc.
set -euo pipefail
cd "$(dirname "$0")"

bump=0
electron=0
for a in "$@"; do
  case "$a" in
    --bump) bump=1 ;;
    --electron) electron=1 ;;
    *) echo "不认识的参数：$a" >&2; exit 2 ;;
  esac
done

if [ "$(uname)" != "Darwin" ]; then
  echo "只能在 macOS 上编译。" >&2
  exit 1
fi
for tool in cargo swiftc codesign; do
  if ! command -v "$tool" >/dev/null; then
    echo "缺少 $tool。需要 Rust 1.82+ 和 Xcode 命令行工具（xcode-select --install）。" >&2
    exit 1
  fi
done

mkdir -p build
n=1
if [ -f build/build-number ]; then n=$(cat build/build-number); fi
if [ "$bump" = 1 ]; then n=$((n + 1)); fi
echo "$n" > build/build-number
sign="${AUI_SIGN_ID:--}"

# bundle <name> <id> <executable> <menu bar app: true|false>
bundle() {
  local app="build/$1.app"
  # A fresh copy: overwriting a signed program in place can make macOS kill it.
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS"
  cp "$3" "$app/Contents/MacOS/$1"
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$2</string>
  <key>CFBundleName</key><string>$1</string>
  <key>CFBundleExecutable</key><string>$1</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.0.$n</string>
  <key>CFBundleVersion</key><string>$n</string>
  <key>LSMinimumSystemVersion</key><string>14.2</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSUIElement</key><$4/>
</dict></plist>
PLIST
  codesign --force --sign "$sign" --identifier "$2" "$app"
}

echo "== 测量程序（第 $n 版）"
AUI_PROBE_BUILD="$n" cargo build --release --locked --target-dir target
rm -f build/aui-probe
cp target/release/aui-probe build/aui-probe
bundle AuiProbe dev.aglet.aui-probe target/release/aui-probe true
if [ "$bump" = 1 ]; then
  echo "好了：AuiProbe.app 已换成第 $n 版，测试窗口没动。"
  exit 0
fi

echo "== AppKit 测试窗口"
bundle AuiFixtureAppKit dev.aglet.aui-probe.fixture.appkit target/release/aui-fixture-appkit false

echo "== SwiftUI 测试窗口"
if swiftc -swift-version 5 -O -target "$(uname -m)-apple-macos14.2" \
    -o target/aui-fixture-swiftui fixtures/swiftui/main.swift; then
  bundle AuiFixtureSwiftUI dev.aglet.aui-probe.fixture.swiftui target/aui-fixture-swiftui false
else
  echo "⚠️  SwiftUI 测试窗口编译失败，其余照常可用。请把上面的报错发回来。"
fi

if [ "$electron" = 1 ]; then
  echo "== Electron 测试窗口"
  # Recent Electron versions no longer download their binary on install.
  (cd fixtures/electron && npm ci --no-audit --no-fund && npx --no-install install-electron)
fi
echo "好了。下一步：./build/aui-probe check"
