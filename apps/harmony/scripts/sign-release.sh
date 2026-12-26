#!/bin/bash
# Build/sign the App Pack for AppGallery. Only the final verified .app leaves staging.
set +x
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  cat <<'HELP'
Run from apps/harmony
  bash scripts/sign-release.sh --build           Build a release App Pack, sign and verify both layers
  bash scripts/sign-release.sh [unsigned.app]    Sign the existing release App Pack
  bash scripts/sign-release.sh --check [file]    Check an unsigned release pack without signing material
  bash scripts/sign-release.sh --verify [file]   Verify a signed market pack using the public .cer and .p7b

Default input is build/outputs/default/harmony-default-unsigned.app.
Default output is release/market/Vital-<version>-signed.app.
Keep vital-release.{p12,pwd,cer,p7b} in ~/.config/vital/harmony/release or VITAL_RELEASE_KEYS.
Use directory mode 700 and mode 600 on .p12 and .pwd. Use the vital-release alias and
the same one-line password for the private key and keystore. Never pass passwords as options.
To use an existing signer, set VITAL_SIGNER_DIR and VITAL_SIGNER_ALIAS. You can override
VITAL_SIGNER_CERT and VITAL_SIGNER_PASSFILE with filenames in that private directory.
The Profile always comes from VITAL_RELEASE_KEYS/vital-release.p7b.
HELP
  exit 0
fi

ide="${DEVECO_HOME:-/Applications/DevEco-Studio.app/Contents}"
export DEVECO_SDK_HOME="${DEVECO_SDK_HOME:-$ide/sdk}"
export JAVA_HOME="$ide/jbr/Contents/Home"
export PATH="$ide/tools/node/bin:$ide/tools/ohpm/bin:$JAVA_HOME/bin:$PATH"
unset JAVA_TOOL_OPTIONS JDK_JAVA_OPTIONS _JAVA_OPTIONS NODE_OPTIONS
if [[ "${1:-}" == "--build" ]]; then
  [[ $# == 1 ]] || { echo "Use --build by itself." >&2; exit 2; }
  "$ide/tools/hvigor/bin/hvigorw" --mode project -p product=default -p buildMode=release assembleApp --no-daemon
  shift
fi
exec python3 -I scripts/sign-release.py "$@"
