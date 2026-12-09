#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}"
tools="$sdk/build-tools/34.0.0"
platform="$sdk/platforms/android-34/android.jar"
jdk="${JAVA_HOME:-}"
if [[ ! -x "$jdk/bin/javac" ]] || [[ $("$jdk/bin/javac" -version 2>&1) != "javac 21."* ]]; then
    jdk="$(/usr/libexec/java_home -v 21 2>/dev/null)" || {
        echo "需要本机 JDK 21。" >&2
        exit 1
    }
fi
if [[ $("$jdk/bin/javac" -version 2>&1) != "javac 21."* ]]; then
    echo "需要本机 JDK 21。" >&2
    exit 1
fi
export JAVA_HOME="$jdk"
export PATH="$JAVA_HOME/bin:$PATH"

if [[ ! -f "$platform" ]]; then
    echo "找不到 Android SDK platforms;android-34（$platform）。" >&2
    exit 1
fi
for tool in aapt2 d8 zipalign apksigner; do
    if [[ ! -x "$tools/$tool" ]]; then
        echo "找不到 Android SDK build-tools;34.0.0 中的 $tool。" >&2
        exit 1
    fi
done
# Build Tools 34's D8 can fail on class files emitted by JDK 21.
d8="$sdk/cmdline-tools/latest/bin/d8"
[[ -x "$d8" ]] || d8="$tools/d8"

# 硬件直写工具随 APK 内置：运行时由 APK 释放并经 TvService 拷进 mitv.service 私有目录。
assets_src="$PWD/../Assets"
for jar in MtkDirectTool.jar VolDirectTool.jar; do
    if [[ ! -f "$assets_src/$jar" ]]; then
        echo "找不到内置资产 $assets_src/$jar。" >&2
        exit 1
    fi
done

umask 077
mkdir -p build .keystore
work="$(mktemp -d "$PWD/build/work.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir "$work/classes" "$work/dex" "$work/assets"
cp "$assets_src/MtkDirectTool.jar" "$assets_src/VolDirectTool.jar" "$work/assets/"

"$tools/aapt2" compile --dir res -o "$work/res.zip"
"$tools/aapt2" link -I "$platform" --manifest AndroidManifest.xml -A "$work/assets" \
    -o "$work/unsigned.apk" "$work/res.zip"
javac --release 17 -encoding UTF-8 -classpath "$platform" -d "$work/classes" src/com/monitorswitch/ble/*.java
jar cf "$work/classes.jar" -C "$work/classes" .
"$d8" --release --min-api 34 --lib "$platform" --output "$work/dex" "$work/classes.jar"
(
    cd "$work/dex"
    zip -q "$work/unsigned.apk" classes.dex
)
"$tools/zipalign" -f 4 "$work/unsigned.apk" "$work/aligned.apk"

keystore="${ANDROID_KEYSTORE_PATH:-.keystore/monitorswitch.jks}"
ks_alias="${ANDROID_KEY_ALIAS:-monitorswitch}"
ks_pass="${ANDROID_KEYSTORE_PASS:-android}"
key_pass="${ANDROID_KEY_PASS:-$ks_pass}"
if [[ ! -f "$keystore" ]]; then
    if [[ -n "${ANDROID_KEYSTORE_PATH:-}" ]]; then
        echo "找不到指定的签名密钥：$keystore" >&2
        exit 1
    fi
    keytool -genkeypair -storetype JKS -keystore "$work/monitorswitch.jks" \
        -storepass "$ks_pass" -keypass "$key_pass" -alias "$ks_alias" \
        -dname 'CN=MonitorSwitch BLE' -keyalg RSA -keysize 2048 -validity 10000
    # Keep the same signing key across rebuilds, including concurrent invocations.
    ln "$work/monitorswitch.jks" "$keystore" 2>/dev/null || [[ -f "$keystore" ]]
fi
"$tools/apksigner" sign --ks "$keystore" --ks-key-alias "$ks_alias" \
    --ks-pass "pass:$ks_pass" --key-pass "pass:$key_pass" --out "$work/MonitorSwitchBLE.apk" "$work/aligned.apk"
"$tools/apksigner" verify --verbose "$work/MonitorSwitchBLE.apk"
chmod 644 "$work/MonitorSwitchBLE.apk"
mv "$work/MonitorSwitchBLE.apk" build/MonitorSwitchBLE.apk
echo "构建完成：$PWD/build/MonitorSwitchBLE.apk"
