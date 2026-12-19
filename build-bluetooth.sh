#!/bin/bash
set -euo pipefail
cd -- "$(dirname -- "$0")/蓝牙组件"

sdk=${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}
platform=${N10_ANDROID_JAR:-$sdk/platforms/android-30/android.jar}
tools=${N10_ANDROID_BUILD_TOOLS:-$sdk/build-tools/36.0.0}
keystore=${N10_DEBUG_KEYSTORE:-$HOME/.android/debug.keystore}
for path in "$platform" "$tools/d8" "$tools/aapt" "$tools/zipalign" "$tools/apksigner"; do
  if [[ ! -f "$path" ]]; then
    printf '缺少 %s。请先安装 Android SDK Platform 30 和 Build Tools 36.0.0。\n' "$path" >&2
    exit 1
  fi
done
for path in BluetoothHost PenServer.dex '汉王手写蓝牙.apk'; do
  if [[ -e "$path" ]]; then
    printf '已存在 %s。要重新构建，请先把现有组件移出本目录。\n' "$path" >&2
    exit 1
  fi
done
if [[ -n ${JAVA_HOME:-} ]]; then
  export PATH="$JAVA_HOME/bin:$PATH"
fi

stage=$(mktemp -d "$PWD/.n10-bt-build.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
mkdir -p "$stage"/{host,app,app-dex,pen,pen-dex}
xcrun clang -O2 -fobjc-arc -framework Foundation -framework CoreBluetooth \
  -Wl,-sectcreate,__TEXT,__info_plist,Info.plist BluetoothHost.m -o "$stage/host/BluetoothHost"
codesign --sign - "$stage/host/BluetoothHost"
codesign --verify --strict "$stage/host/BluetoothHost"

javac --release 8 -classpath "$platform" -d "$stage/app" Android源码/hanvon/ble/*.java
javac --release 8 -d "$stage/pen" PenServer.java
jar cf "$stage/app.jar" -C "$stage/app" .
jar cf "$stage/pen.jar" -C "$stage/pen" .
"$tools/d8" --lib "$platform" --min-api 29 --output "$stage/app-dex" "$stage/app.jar"
"$tools/d8" --lib "$platform" --min-api 29 --output "$stage/pen-dex" "$stage/pen.jar"
"$tools/aapt" package -f -M Android源码/AndroidManifest.xml -I "$platform" -F "$stage/unsigned.apk"
( cd -- "$stage/app-dex" && "$tools/aapt" add "$stage/unsigned.apk" classes.dex )
"$tools/zipalign" -f 4 "$stage/unsigned.apk" "$stage/aligned.apk"

# Android 的标准调试签名用于本机编译的测试 APK。
if [[ ! -f "$keystore" ]]; then
  mkdir -p -- "$(dirname -- "$keystore")"
  keytool -genkeypair -keystore "$keystore" -storepass android -keypass android \
    -alias androiddebugkey -dname 'CN=Android Debug,O=Android,C=US' \
    -keyalg RSA -keysize 2048 -validity 10000
fi
"$tools/apksigner" sign --ks "$keystore" --ks-key-alias androiddebugkey \
  --ks-pass pass:android --key-pass pass:android --v4-signing-enabled false \
  --out "$stage/signed.apk" "$stage/aligned.apk"
"$tools/apksigner" verify "$stage/signed.apk"
mv "$stage/host/BluetoothHost" BluetoothHost
mv "$stage/pen-dex/classes.dex" PenServer.dex
mv "$stage/signed.apk" '汉王手写蓝牙.apk'
printf '已构建 Mac 和汉王端的蓝牙组件。\n'
