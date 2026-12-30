#!/bin/bash
# HongGuoAddOn 构建：macOS + Xcode（iPhoneOS SDK），产出未签名
# HongGuoAddOn.framework，导入 LiveContainer 后由宿主签名（与 tweaks
# 导入路径一致）。不需要建 Xcode 工程，swiftc + clang 直接组装。
#
# 前置：Resources/hgcore.js 必须先放好（GuoDuo 仓库
# HongGuo/Resources/hgcore.js，GPL-3.0，见 README「许可证」）。
# 没有这个文件脚本直接报错退出，不产出残缺 framework。
set -euo pipefail
cd "$(dirname "$0")"

DEPLOYMENT_TARGET="${DEPLOYMENT_TARGET:-16.0}"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
OUT_DIR="build"
FRAMEWORK="$OUT_DIR/HongGuoAddOn.framework"

if [ ! -f Resources/hgcore.js ]; then
  echo "缺少 Resources/hgcore.js" >&2
  echo "请从 https://github.com/81199000/GuoDuo 取 HongGuo/Resources/hgcore.js" >&2
  echo "放到本目录 Resources/hgcore.js 后再构建（GPL-3.0，自用不分发不触发开源义务；分发须开源，见 README）。" >&2
  exit 1
fi

rm -rf "$FRAMEWORK"
mkdir -p "$FRAMEWORK/Headers" "$OUT_DIR/obj"

echo "==> 编译 Entry.m（constructor）"
clang -arch arm64 -isysroot "$SDK" \
  -miphoneos-version-min="$DEPLOYMENT_TARGET" \
  -fobjc-arc -fvisibility=hidden \
  -c Sources/Entry.m -o "$OUT_DIR/obj/Entry.o"

echo "==> 编译 Swift 源码并链接 framework 可执行文件"
# shellcheck disable=SC2046
swiftc \
  -sdk "$SDK" \
  -target "arm64-apple-ios$DEPLOYMENT_TARGET" \
  -module-name HongGuoAddOn \
  -emit-library \
  -O \
  -whole-module-optimization \
  -Xlinker -install_name -Xlinker "@rpath/HongGuoAddOn.framework/HongGuoAddOn" \
  -framework UIKit -framework SwiftUI -framework AVFoundation \
  -framework JavaScriptCore -framework Foundation -framework MediaPlayer \
  Sources/*.swift Sources/Views/*.swift "$OUT_DIR/obj/Entry.o" \
  -o "$FRAMEWORK/HongGuoAddOn"

echo "==> 组装 bundle 资源"
cp Resources/hgcore.js "$FRAMEWORK/hgcore.js"
# 桌面图标运行时由 Icon.swift 代码绘制并以 iconData 注册；icon.png
# 只是 bundle 里的静态副本，没有也不影响注册，有才拷。
if [ -f Resources/icon.png ]; then cp Resources/icon.png "$FRAMEWORK/icon.png"; fi
cp HongGuoAddOn-Info.plist "$FRAMEWORK/Info.plist"
cp HongGuoAddOn.h "$FRAMEWORK/Headers/HongGuoAddOn.h"

# ad-hoc 签名占位：宿主导入时会重签；本地先签一遍方便 file/otool 检查。
codesign --force --sign - "$FRAMEWORK" >/dev/null 2>&1 || true

echo "==> 完成: $FRAMEWORK"
du -sh "$FRAMEWORK"
file "$FRAMEWORK/HongGuoAddOn"
echo "导入：LiveContainer 设置 → 插件管理 → 右上角 + → 选择 HongGuoAddOn.framework，重启宿主后生效。"
