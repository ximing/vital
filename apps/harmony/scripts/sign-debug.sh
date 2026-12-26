#!/bin/bash
# Sign an existing Vital debug HAP. Keep the key, password and profile outside the checkout.
set -euo pipefail
set +x
umask 077
cd "$(dirname "$0")/.."
ide="${DEVECO_HOME:-/Applications/DevEco-Studio.app/Contents}"
java="$ide/jbr/Contents/Home/bin/java"
jar="${DEVECO_SDK_HOME:-$ide/sdk}/default/openharmony/toolchains/lib/hap-sign-tool.jar"
keys="${VITAL_DEBUG_KEYS:-$HOME/.config/vital/harmony/debug}"
input="${1:-entry/build/default/outputs/default/entry-default-unsigned.hap}"
version="$(node -p "JSON.parse(require('node:fs').readFileSync('AppScope/app.json5')).app.versionName")"
output="${2:-release/Vital-$version-debug-signed.hap}"
for ext in p12 pwd cer p7b; do
  if [[ ! -s "$keys/vital-debug.$ext" ]]; then
    echo "Missing vital-debug.$ext in the signing directory." >&2
    exit 1
  fi
done
node scripts/check-hap.mjs "$input"
unzip -p "$input" module.json | node -e "
  const app = JSON.parse(require('node:fs').readFileSync(0)).app
  if (app.buildMode !== 'debug') throw Error('Only debug builds may use a debug profile')
"
work="$(mktemp -d "${TMPDIR:-/tmp}/vital-sign.XXXXXXXX")"
trap 'rm -f -- "$work/sign.args" "$work/verified.cer" "$work/verified.p7b" "$work/out.hap" && rmdir "$work"' EXIT
# Keep passwords out of command-line arguments and the build log.
node - "$work" "$jar" "$keys" "$input" <<'JS'
const fs = require('node:fs')
const [work, jar, keys, input] = process.argv.slice(2)
const key = keys + '/vital-debug'
for (const ext of ['pwd', 'p12']) {
  if ((fs.statSync(key + '.' + ext).mode & 0o077) !== 0) throw Error('Use chmod 600 for the signing password and private key')
}
const password = fs.readFileSync(key + '.pwd', 'utf8').replace(/\r?\n$/, '')
if (!password || /[\r\n\0]/.test(password)) throw Error('Expected a single-line keystore password')
const args = ['-jar', jar, 'sign-app', '-mode', 'localSign', '-keyAlias', 'vital-debug',
  '-keyPwd', password, '-appCertFile', key + '.cer', '-profileFile', key + '.p7b',
  '-inFile', input, '-signAlg', 'SHA256withECDSA', '-keystoreFile', key + '.p12',
  '-keystorePwd', password, '-outFile', work + '/out.hap', '-compatibleVersion', '20']
fs.writeFileSync(work + '/sign.args', args.map(v => JSON.stringify(v)).join('\n'), { mode: 0o600 })
JS
"$java" "@$work/sign.args"
"$java" -jar "$jar" verify-app -inFile "$work/out.hap" -outCertChain "$work/verified.cer" -outProfile "$work/verified.p7b"
cmp -s "$keys/vital-debug.p7b" "$work/verified.p7b" || { echo "Unexpected embedded profile" >&2; exit 1; }
node scripts/check-hap.mjs "$work/out.hap"
mkdir -p "$(dirname "$output")"
mv "$work/out.hap" "$output"
echo "Verified debug package: $output"
