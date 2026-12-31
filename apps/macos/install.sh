#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

app_name="${VITAL_APP_NAME:-Vital Native.app}"
src="$PWD/.build/$app_name"
dest="$HOME/Applications/$app_name"
backups="$HOME/Library/Application Support/plus.aimo.vital.mac/Backups"

if [[ ! -d "$src" ]]; then
  echo "未找到构建产物 $src，请先运行 ./build.sh" >&2
  exit 1
fi

if pgrep -f "$dest/Contents/MacOS/VitalMac" >/dev/null 2>&1; then
  echo "正在退出旧版 Vital Native 客户端..."
  pkill -TERM -f "$dest/Contents/MacOS/VitalMac" >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6; do
    if ! pgrep -f "$dest/Contents/MacOS/VitalMac" >/dev/null 2>&1; then break; fi
    sleep 0.3
  done
  if pgrep -f "$dest/Contents/MacOS/VitalMac" >/dev/null 2>&1; then
    pkill -KILL -f "$dest/Contents/MacOS/VitalMac" >/dev/null 2>&1 || true
    sleep 0.3
  fi
fi

mkdir -p "$HOME/Applications" "$backups"
if [[ -d "$dest" ]]; then
  stamp="$(date +%Y%m%d-%H%M%S)"
  backup="$backups/VitalNative-$stamp.app"
  mv "$dest" "$backup"
  echo "已备份旧版至 $backup"
fi

cp -R "$src" "$dest"
codesign --verify --strict "$dest"
lsreg="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$lsreg" ]]; then
  "$lsreg" -f "$dest" >/dev/null 2>&1 || true
fi
echo "已安装 $dest（与 /Applications/Vital.app 独立并行）"
