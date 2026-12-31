#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

app_name="${VITAL_APP_NAME:-Vital.app}"
src="$PWD/.build/$app_name"
dest="$HOME/Applications/$app_name"
legacy_dest="$HOME/Applications/Vital Native.app"
backups="$HOME/Library/Application Support/plus.aimo.vital.mac/Backups"

if [[ ! -d "$src" ]]; then
  echo "未找到构建产物 $src，请先运行 ./build.sh" >&2
  exit 1
fi

stop_running() {
  local target_bin="$1/Contents/MacOS/VitalMac"
  if pgrep -f "$target_bin" >/dev/null 2>&1; then
    echo "正在退出旧版 Vital 客户端 ($1)..."
    pkill -TERM -f "$target_bin" >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6; do
      if ! pgrep -f "$target_bin" >/dev/null 2>&1; then break; fi
      sleep 0.3
    done
    if pgrep -f "$target_bin" >/dev/null 2>&1; then
      pkill -KILL -f "$target_bin" >/dev/null 2>&1 || true
      sleep 0.3
    fi
  fi
}

stop_running "$dest"
if [[ "$legacy_dest" != "$dest" && -d "$legacy_dest" ]]; then
  stop_running "$legacy_dest"
fi

mkdir -p "$HOME/Applications" "$backups"
stamp="$(date +%Y%m%d-%H%M%S)"
if [[ -d "$dest" ]]; then
  backup="$backups/Vital-$stamp.app"
  mv "$dest" "$backup"
  echo "已备份旧版至 $backup"
fi
if [[ "$legacy_dest" != "$dest" && -d "$legacy_dest" ]]; then
  legacy_backup="$backups/VitalNative-legacy-$stamp.app"
  mv "$legacy_dest" "$legacy_backup"
  echo "已迁移旧命名应用至 $legacy_backup"
fi

cp -R "$src" "$dest"
codesign --verify --strict "$dest"
lsreg="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$lsreg" ]]; then
  "$lsreg" -f "$dest" >/dev/null 2>&1 || true
fi
echo "已安装 $dest（Bundle ID: plus.aimo.vital.mac）"
