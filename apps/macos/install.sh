#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

app_name="${VITAL_APP_NAME:-Vital.app}"
if [[ -z "$app_name" || "$app_name" == *"/"* || "$app_name" == *".."* || "$app_name" == "." ]]; then
  echo "无效的 VITAL_APP_NAME: $app_name" >&2
  exit 1
fi
src="$PWD/.build/$app_name"
dest="$HOME/Applications/$app_name"
legacy_dest="$HOME/Applications/Vital Native.app"
backups="$HOME/Library/Application Support/plus.aimo.vital.mac/Backups"

if [[ ! -d "$src" ]]; then
  echo "未找到构建产物 $src，请先运行 ./build.sh" >&2
  exit 1
fi

escape_ere() {
  printf '%s' "$1" | sed -e 's/[][(){}.+*?^$|\\]/\\&/g'
}

stop_running() {
  local target_bin="$1/Contents/MacOS/VitalMac"
  local pattern="^$(escape_ere "$target_bin")([[:space:]]|\$)"
  if pgrep -u "$UID" -f "$pattern" >/dev/null 2>&1; then
    echo "正在退出旧版 Vital 客户端 ($1)..."
    osascript -e 'tell application id "plus.aimo.vital.mac" to quit' >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6; do
      if ! pgrep -u "$UID" -f "$pattern" >/dev/null 2>&1; then return 0; fi
      sleep 0.3
    done
    pkill -TERM -u "$UID" -f "$pattern" >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6; do
      if ! pgrep -u "$UID" -f "$pattern" >/dev/null 2>&1; then return 0; fi
      sleep 0.3
    done
    if pgrep -u "$UID" -f "$pattern" >/dev/null 2>&1; then
      pkill -KILL -u "$UID" -f "$pattern" >/dev/null 2>&1 || true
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
