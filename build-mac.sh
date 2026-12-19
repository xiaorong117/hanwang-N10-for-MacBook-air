#!/bin/bash
set -euo pipefail
cd -- "$(dirname -- "$0")/Mac原生组件"

app='汉王 Mac 手写.app'
if [[ -e "$app" ]]; then
  printf '已存在 %s。要重新构建，请先退出这个应用并把现有副本移出本目录。\n' "$app" >&2
  exit 1
fi

stage=$(mktemp -d .n10-mac-build.XXXXXX)
trap 'rm -rf -- "$stage"' EXIT
bundle="$stage/$app"
mkdir -p "$bundle/Contents/MacOS"
cp Info.plist "$bundle/Contents/Info.plist"
xcrun clang -O2 -fobjc-arc -framework AppKit -framework ApplicationServices \
  MacInk.m -o "$bundle/Contents/MacOS/HanvonMacInk"
codesign --sign - "$bundle"
codesign --verify --strict "$bundle"
mv "$bundle" "$app"
printf '已构建 %s。请用启动脚本打开。\n' "$app"
