#!/bin/bash
# HongGuoAddOn 构建：macOS + Xcode（iPhoneOS SDK），产出未签名
# HongGuoAddOn.framework，导入 LiveContainer 后由宿主签名。
# 不需要建 Xcode 工程，swiftc + clang 直接组装。
#
# 界面与功能整套移植自果多 GuoDuo（GPL-3.0，见 NOTICE），源码在
# Sources/GuoDuo/。二进制资源不进仓库：hgcore.js、字体、Logo/家族
# 图标都按 Resources/hgcore.pin 钉住的 GuoDuo commit 现取，
# hgcore.js 校验 SHA-256，上游更新不会静默改变构建产物。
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

file_sha256() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    sha256sum "$1" | awk '{print $1}'
  fi
}

# 二进制资源清单：本地路径|GuoDuo 仓库内路径
ASSETS=(
  "Resources/hgcore.js|${HGCORE_PATH}"
  "Resources/MaShanZheng-Regular.ttf|HongGuo/Resources/Fonts/MaShanZheng-Regular.ttf"
  "Resources/AppLogo.png|HongGuo/Assets.xcassets/AppLogo.imageset/logo.png"
  "Resources/FamilyGuoDuo.png|HongGuo/Assets.xcassets/FamilyGuoDuo.imageset/icon.png"
  "Resources/FamilyDouDuo.png|HongGuo/Assets.xcassets/FamilyDouDuo.imageset/icon.png"
  "Resources/FamilyOneDuo.png|HongGuo/Assets.xcassets/FamilyOneDuo.imageset/icon.png"
  "Resources/FamilyYinDuo.png|HongGuo/Assets.xcassets/FamilyYinDuo.imageset/icon.png"
)

need_fetch=0
for entry in "${ASSETS[@]}"; do
  local_path="${entry%%|*}"
  if [ ! -f "$local_path" ]; then need_fetch=1; fi
done
if [ -f Resources/hgcore.js ] && [ "$(file_sha256 Resources/hgcore.js)" != "$HGCORE_SHA256" ]; then
  need_fetch=1
fi

if [ "$need_fetch" = "1" ]; then
  echo "==> 按钉版本取二进制资源（GuoDuo ${HGCORE_COMMIT}）"
  ASSET_TMP="$(mktemp -d)"
  trap 'rm -rf "$ASSET_TMP"' EXIT
  git init -q "$ASSET_TMP/repo"
  git -C "$ASSET_TMP/repo" remote add origin "$HGCORE_REPO"
  git -C "$ASSET_TMP/repo" fetch -q --depth 1 origin "$HGCORE_COMMIT"
  for entry in "${ASSETS[@]}"; do
    local_path="${entry%%|*}"
    remote_path="${entry#*|}"
    git -C "$ASSET_TMP/repo" checkout -q FETCH_HEAD -- "$remote_path"
    mkdir -p "$(dirname "$local_path")"
    cp "$ASSET_TMP/repo/$remote_path" "$local_path"
  done
  rm -rf "$ASSET_TMP"
  trap - EXIT
fi
if [ "$(file_sha256 Resources/hgcore.js)" != "$HGCORE_SHA256" ]; then
  echo "hgcore.js SHA-256 与 Resources/hgcore.pin 不符，拒绝构建" >&2
  echo "期望 $HGCORE_SHA256" >&2
  echo "实际 $(file_sha256 Resources/hgcore.js)" >&2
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

echo "==> 收集 Swift 源码"
SWIFT_SOURCES=()
while IFS= read -r f; do SWIFT_SOURCES+=("$f"); done < <(find Sources -name '*.swift' | sort)
echo "    共 ${#SWIFT_SOURCES[@]} 个 Swift 文件"

echo "==> 编译 Swift 源码并链接 framework 可执行文件"
swiftc \
  -sdk "$SDK" \
  -target "arm64-apple-ios$DEPLOYMENT_TARGET" \
  -module-name HongGuoAddOn \
  -swift-version 5 \
  -emit-library \
  -O \
  -whole-module-optimization \
  -Xlinker -install_name -Xlinker "@rpath/HongGuoAddOn.framework/HongGuoAddOn" \
  -framework UIKit -framework SwiftUI -framework AVFoundation \
  -framework AVKit -framework JavaScriptCore -framework Foundation \
  -framework MediaPlayer -framework CryptoKit -framework Security \
  -framework Photos -framework PhotosUI -framework Network \
  -framework WebKit -framework QuartzCore -framework CoreImage \
  -framework CoreText -framework UniformTypeIdentifiers \
  -framework OSLog -framework Combine -framework UserNotifications -lcompression \
  "${SWIFT_SOURCES[@]}" "$OUT_DIR/obj/Entry.o" \
  -o "$FRAMEWORK/HongGuoAddOn"

echo "==> 组装 bundle 资源"
cp Resources/hgcore.js "$FRAMEWORK/hgcore.js"
cp Resources/MaShanZheng-Regular.ttf "$FRAMEWORK/MaShanZheng-Regular.ttf"
cp Resources/AppLogo.png "$FRAMEWORK/AppLogo.png"
cp Resources/FamilyGuoDuo.png "$FRAMEWORK/FamilyGuoDuo.png"
cp Resources/FamilyDouDuo.png "$FRAMEWORK/FamilyDouDuo.png"
cp Resources/FamilyOneDuo.png "$FRAMEWORK/FamilyOneDuo.png"
cp Resources/FamilyYinDuo.png "$FRAMEWORK/FamilyYinDuo.png"
cp Resources/Fonts-OFL.txt "$FRAMEWORK/Fonts-OFL.txt"
cp HongGuoAddOn-Info.plist "$FRAMEWORK/Info.plist"
cp HongGuoAddOn.h "$FRAMEWORK/Headers/HongGuoAddOn.h"
cp NOTICE "$FRAMEWORK/NOTICE"

# ad-hoc 签名占位：宿主导入时会重签；本地先签一遍方便 file/otool 检查。
codesign --force --sign - "$FRAMEWORK" >/dev/null 2>&1 || true

echo "==> 完成: $FRAMEWORK"
du -sh "$FRAMEWORK"
file "$FRAMEWORK/HongGuoAddOn"
echo "导入：LiveContainer 设置 → 插件管理 → 右上角 + → 选择 HongGuoAddOn.framework，重启宿主后生效。"
