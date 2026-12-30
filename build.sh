#!/bin/bash
# HongGuoAddOn 构建：macOS + Xcode（iPhoneOS SDK），产出未签名
# HongGuoAddOn.framework，导入 LiveContainer 后由宿主签名（与 tweaks
# 导入路径一致）。不需要建 Xcode 工程，swiftc + clang 直接组装。
#
# 前置：取源 JS 核心 hgcore.js 来自 GuoDuo（GPL-3.0，见 NOTICE），
# 不进仓库。版本钉在 Resources/hgcore.pin（commit + SHA-256）：
# 本地已有且哈希相符就不联网；缺失或哈希不符（例如 CI 现取了上游
# HEAD）就按钉住的 commit 重新取并校验，校验不过直接报错退出，
# 不产出残缺或版本不明的 framework。
set -euo pipefail
cd "$(dirname "$0")"

DEPLOYMENT_TARGET="${DEPLOYMENT_TARGET:-18.4}"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
OUT_DIR="build"
FRAMEWORK="$OUT_DIR/HongGuoAddOn.framework"

pin_value() {
  sed -n "s/^$1=//p" Resources/hgcore.pin | head -n 1
}
HGCORE_REPO="$(pin_value repo)"
HGCORE_COMMIT="$(pin_value commit)"
HGCORE_PATH="$(pin_value path)"
HGCORE_SHA256="$(pin_value sha256)"
if [ -z "$HGCORE_REPO" ] || [ -z "$HGCORE_COMMIT" ] || [ -z "$HGCORE_PATH" ] || [ -z "$HGCORE_SHA256" ]; then
  echo "Resources/hgcore.pin 不完整（需要 repo/commit/path/sha256 四行）" >&2
  exit 1
fi

hgcore_sha256() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    sha256sum "$1" | awk '{print $1}'
  fi
}

if [ ! -f Resources/hgcore.js ] || [ "$(hgcore_sha256 Resources/hgcore.js)" != "$HGCORE_SHA256" ]; then
  echo "==> 按钉版本取 hgcore.js（GuoDuo ${HGCORE_COMMIT}）"
  HGCORE_TMP="$(mktemp -d)"
  trap 'rm -rf "$HGCORE_TMP"' EXIT
  git init -q "$HGCORE_TMP/repo"
  git -C "$HGCORE_TMP/repo" remote add origin "$HGCORE_REPO"
  git -C "$HGCORE_TMP/repo" fetch -q --depth 1 origin "$HGCORE_COMMIT"
  git -C "$HGCORE_TMP/repo" checkout -q FETCH_HEAD -- "$HGCORE_PATH"
  cp "$HGCORE_TMP/repo/$HGCORE_PATH" Resources/hgcore.js
  rm -rf "$HGCORE_TMP"
  trap - EXIT
fi
if [ "$(hgcore_sha256 Resources/hgcore.js)" != "$HGCORE_SHA256" ]; then
  echo "hgcore.js SHA-256 与 Resources/hgcore.pin 不符，拒绝构建" >&2
  echo "期望 $HGCORE_SHA256" >&2
  echo "实际 $(hgcore_sha256 Resources/hgcore.js)" >&2
  exit 1
fi
echo "==> hgcore.js 已校验（GuoDuo ${HGCORE_COMMIT}）"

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
