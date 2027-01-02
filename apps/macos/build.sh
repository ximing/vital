#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
arch="$(uname -m)"
echo "Building Vital macOS native app for $arch"

bin_path=""
if swift package dump-package >/dev/null 2>&1; then
  swift test
  swift build -c release
  bin_path=".build/release/VitalMac"
else
  echo "检测到本机 SwiftPM 不可用（仅 Command Line Tools 环境），切换至 swiftc 全模块直编。" >&2
  mkdir -p .build/direct .build/ModuleCache
  sdk_path="$(xcrun --show-sdk-path)"
  vfs_args=()
  clt_swift_inc="/Library/Developer/CommandLineTools/usr/include/swift"
  if [[ -f "$clt_swift_inc/module.modulemap" && -f "$clt_swift_inc/bridging.modulemap" ]]; then
    : > .build/direct/empty.modulemap
    cat > .build/direct/clt-fix.yaml <<EOF
version: 0
roots:
  - name: "$clt_swift_inc"
    type: directory
    contents:
      - name: "bridging.modulemap"
        type: file
        external-contents: "$PWD/.build/direct/empty.modulemap"
EOF
    vfs_args=(-vfsoverlay .build/direct/clt-fix.yaml -Xcc -ivfsoverlay -Xcc .build/direct/clt-fix.yaml)
  fi
  modcache="${VITAL_MODCACHE:-$PWD/.build/ModuleCache}"
  mkdir -p "$modcache" .build/direct/me_modules
  jobs="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

  # Build and cache vendored MarkdownEngine static library (rebuilt only when its sources, toolchain, or target change).
  me_sources=()
  while IFS= read -r -d '' file; do
    me_sources+=("$file")
  done < <(find Vendor/MarkdownEngine/Sources/MarkdownEngine -name '*.swift' -print0 | LC_ALL=C sort -z)
  if [[ "${#me_sources[@]}" -eq 0 ]]; then
    echo "未找到 MarkdownEngine 源文件" >&2
    exit 1
  fi
  swiftc_ver="$(swiftc --version 2>&1 | head -n1)"
  me_hash="$(printf '%s\n%s\n%s\n%s\n' "$arch" "$sdk_path" "$swiftc_ver" "$(shasum -a 256 "${me_sources[@]}")" | shasum -a 256 | awk '{print $1}')"
  me_lib=".build/direct/libMarkdownEngine-${me_hash}.a"
  me_mod=".build/direct/me_modules/MarkdownEngine.swiftmodule"
  me_stamp=".build/direct/me_modules/.hash"
  if [[ ! -f "$me_lib" || ! -f "$me_mod" || "$(cat "$me_stamp" 2>/dev/null || true)" != "$me_hash" ]]; then
    echo "Compiling vendored MarkdownEngine ($arch)..." >&2
    rm -f .build/direct/libMarkdownEngine-*.a .build/direct/me_modules/MarkdownEngine.*
    swiftc -O -j "$jobs" -swift-version 5 -parse-as-library \
      -target "${arch}-apple-macosx14.0" \
      -sdk "$sdk_path" \
      "${vfs_args[@]+"${vfs_args[@]}"}" \
      -module-cache-path "$modcache" \
      -module-name MarkdownEngine \
      -emit-library -static \
      -emit-module -emit-module-path "$me_mod" \
      -framework AppKit -framework SwiftUI \
      -o "$me_lib" \
      "${me_sources[@]}"
    printf '%s' "$me_hash" > "$me_stamp"
  fi

  vital_sources=()
  while IFS= read -r -d '' file; do
    vital_sources+=("$file")
  done < <(find Sources/VitalMac -name '*.swift' -print0 | LC_ALL=C sort -z)
  if [[ "${#vital_sources[@]}" -eq 0 ]]; then
    echo "未找到 VitalMac 源文件" >&2
    exit 1
  fi

  swiftc -O -j "$jobs" -swift-version 5 -parse-as-library \
    -target "${arch}-apple-macosx14.0" \
    -sdk "$sdk_path" \
    "${vfs_args[@]+"${vfs_args[@]}"}" \
    -module-cache-path "$modcache" \
    -I .build/direct/me_modules \
    -Xlinker -ObjC \
    -module-name VitalMac \
    -framework AppKit -framework SwiftUI -framework AuthenticationServices \
    -framework Security -framework CryptoKit -framework EventKit -framework UserNotifications \
    -framework CoreImage -framework ServiceManagement -framework Network -framework Carbon \
    -o .build/direct/VitalMac \
    "${vital_sources[@]}" \
    "$me_lib"
  bin_path=".build/direct/VitalMac"
fi

app_name="${VITAL_APP_NAME:-Vital.app}"
if [[ -z "$app_name" || "$app_name" == *"/"* || "$app_name" == *".."* || "$app_name" == "." ]]; then
  echo "无效的 VITAL_APP_NAME: $app_name" >&2
  exit 1
fi
app=".build/$app_name"
icons=".build/AppIcon.iconset"
rm -rf "$app" "$icons"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$icons"
cp "$bin_path" "$app/Contents/MacOS/VitalMac"
cp Info.plist "$app/Contents/Info.plist"

app_version="${VITAL_APP_VERSION:-}"
if [[ -z "$app_version" && -f "../desktop/src-tauri/tauri.conf.json" ]]; then
  app_version="$(python3 -c 'import json; print(json.load(open("../desktop/src-tauri/tauri.conf.json"))["version"])' 2>/dev/null || true)"
fi
if [[ -n "$app_version" ]]; then
  if [[ ! "$app_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z]+)?$ ]]; then
    echo "无效的 VITAL_APP_VERSION: $app_version" >&2
    exit 1
  fi
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${app_version}" "$app/Contents/Info.plist"
fi

icon_png="../desktop/src-tauri/icons/icon.png"
icon_icns="../desktop/src-tauri/icons/icon.icns"
tray_png="../desktop/src-tauri/icons/tray.png"
if [[ -f "$icon_png" ]]; then
  cp "$icon_png" "$app/Contents/Resources/brand-logo.png"
fi
if [[ -f "$tray_png" ]]; then
  cp "$tray_png" "$app/Contents/Resources/tray.png"
fi
if [[ -d "Resources" ]]; then
  cp -R Resources/. "$app/Contents/Resources/"
fi
if [[ -f "$icon_icns" ]]; then
  cp "$icon_icns" "$app/Contents/Resources/AppIcon.icns"
elif [[ -f "$icon_png" ]]; then
  for dim in 16 32 128 256 512; do
    for scale in 1 2; do
      size=$((dim * scale))
      if [[ "$size" -gt 512 ]]; then continue; fi
      suffix=""
      if [[ "$scale" == 2 ]]; then suffix="@2x"; fi
      sips -Z "$size" "$icon_png" --out "$icons/icon_${dim}x${dim}${suffix}.png" >/dev/null
    done
  done
  iconutil -c icns "$icons" -o "$app/Contents/Resources/AppIcon.icns"
fi

identity="${VITAL_SIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
  identity="$(security find-identity -v -p codesigning | awk '/"Apple Development:/{if (!found++) print $2}')"
fi
if [[ -z "$identity" ]]; then
  echo '没有可用的 Apple Development 身份，仅进行本地临时签名（ad-hoc）。' >&2
  identity="-"
fi

if [[ "$identity" == "-" ]]; then
  codesign --force --sign - --entitlements entitlements.plist --timestamp=none "$app"
else
  codesign --force --sign "$identity" --entitlements entitlements.plist --timestamp=none --options runtime "$app"
fi
codesign --verify --strict --verbose "$app"
echo "Built $PWD/$app"
