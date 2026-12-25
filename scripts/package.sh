#!/bin/bash
# 构建 StitchWindow.app，并打成 zip 和 dmg，放在 dist/。
#
#   scripts/package.sh                 同时支持 Apple 芯片和 Intel
#   ARCHS=arm64 scripts/package.sh     只构建一种架构，开发时更快
#
# 其他环境变量：
#   VERSION         写入应用的版本号，默认用 Resources/Info.plist 里的
#   SIGN_IDENTITY   钥匙串中代码签名证书的名称，默认使用临时签名。
#                   临时签名每次构建都是新身份，更新后要重新授予辅助功能权限。
set -euo pipefail
cd "$(dirname "$0")/.."

name=StitchWindow
app=dist/$name.app
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

step() { printf '\n\033[1m%s\033[0m\n' "$*"; }

step "编译"
slices=()
for arch in ${ARCHS:-arm64 x86_64}; do
  # 不同架构可能共用输出目录，编译完立即取走。
  swift build --configuration release --arch "$arch" --product "$name"
  slices+=("$scratch/$arch")
  cp "$(swift build --configuration release --arch "$arch" --show-bin-path)/$name" "$scratch/$arch"
done

step "组装 $app"
rm -rf dist
install -d "$app/Contents/MacOS" "$app/Contents/Resources"
lipo "${slices[@]}" -create -output "$app/Contents/MacOS/$name"
cp Resources/Info.plist "$app/Contents/"
if [[ -n ${VERSION:-} ]]; then
  plutil -replace CFBundleShortVersionString -string "$VERSION" "$app/Contents/Info.plist"
  plutil -replace CFBundleVersion -string "$VERSION" "$app/Contents/Info.plist"
fi

icons=$scratch/AppIcon.iconset
mkdir "$icons"
for points in 16 32 128 256 512; do
  for factor in 1 2; do
    suffix=$([[ $factor == 2 ]] && echo @2x || true)
    pixels=$((points * factor))
    sips --resampleHeightWidth $pixels $pixels Resources/AppIcon.png \
      --out "$icons/icon_${points}x${points}$suffix.png" > /dev/null
  done
done
iconutil --convert icns --output "$app/Contents/Resources/AppIcon.icns" "$icons"

step "签名"
codesign --sign "${SIGN_IDENTITY:--}" --force "$app"
codesign --verify --strict --verbose "$app"

step "打包"
ditto -c -k --keepParent "$app" "dist/$name.zip"
mkdir "$scratch/disk"
cp -R "$app" "$scratch/disk/"
ln -s /Applications "$scratch/disk/"
hdiutil create -quiet -volname "$name" -srcfolder "$scratch/disk" -format UDZO "dist/$name.dmg"

ls -lh dist
