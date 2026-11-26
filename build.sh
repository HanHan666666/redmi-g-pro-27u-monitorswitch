#!/bin/zsh
# 构建 MonitorSwitch.app
# 签名策略（优先级从高到低）：
#   1. 环境变量 CODESIGN_IDENTITY 指定证书（如 CODESIGN_IDENTITY="MonitorSwitch Dev" ./build.sh）
#   2. 自动探测本机钥匙串中名为 "MonitorSwitch Dev" 的自签名代码签名证书（重编译安装不掉辅助功能权限）
#   3. 回退为 ad-hoc 签名（-）
set -euo pipefail
cd "$(dirname "$0")"

VERSION="$(tr -d '\r\n' < VERSION.txt)"
if [[ ! "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]]; then
  echo "无效的 macOS 版本号: $VERSION" >&2
  exit 1
fi

APP=build/MonitorSwitch.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

swiftc -O -swift-version 5 -parse-as-library \
  -target arm64-apple-macos13.0 \
  macos/Sources/Core/*.swift \
  macos/Sources/App/*.swift \
  -o "$APP/Contents/MacOS/MonitorSwitch"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>MonitorSwitch</string>
    <key>CFBundleDisplayName</key><string>MonitorSwitch</string>
    <key>CFBundleIdentifier</key><string>com.wuhan.monitorswitch</string>
    <key>CFBundleExecutable</key><string>MonitorSwitch</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$APP/Contents/Info.plist"

# 图标（首次请先跑 ./make_icon.sh 生成 Assets/AppIcon.icns 与 Assets/MenuBarMI.png）
if [ -f Assets/AppIcon.icns ]; then
  mkdir -p "$APP/Contents/Resources"
  cp Assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi
if [ -f Assets/MenuBarMI.png ]; then
  mkdir -p "$APP/Contents/Resources"
  cp Assets/MenuBarMI.png "$APP/Contents/Resources/MenuBarMI.png"
fi

# 设备端工具（寄存器直写来自 Mimonitor_Toolbox/MIT；音量直写为本项目自研）
for jar in MtkDirectTool VolDirectTool; do
  if [ -f "Assets/${jar}.jar" ]; then
    mkdir -p "$APP/Contents/Resources"
    cp "Assets/${jar}.jar" "$APP/Contents/Resources/${jar}.jar"
  fi
done

SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -Fq '"MonitorSwitch Dev"'; then
    SIGN_IDENTITY="MonitorSwitch Dev"
  else
    SIGN_IDENTITY="-"
  fi
fi

codesign --force --deep --sign "$SIGN_IDENTITY" "$APP"
echo "✅ 构建完成: $PWD/$APP（签名: $SIGN_IDENTITY）"
