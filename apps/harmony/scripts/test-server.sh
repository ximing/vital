#!/bin/bash
# Runs migration and Fastify.inject in a private directory on a Unix socket.
set -euo pipefail
cd "$(dirname "$0")/.."
base="$PWD"
server="$base/../server"
tsx="$server/node_modules/.bin/tsx"
if [[ ! -x "$tsx" ]]; then
  echo "Run pnpm install and build the server dependencies first." >&2
  exit 1
fi
if [[ -n "${PG_BIN:-}" ]]; then
  export PATH="$PG_BIN:$PATH"
fi
for tool in initdb pg_ctl node; do
  command -v "$tool" > /dev/null || { echo "Missing $tool. Set PG_BIN to your PostgreSQL bin directory." >&2; exit 1; }
done

work="$(mktemp -d /tmp/vital-harmony-pg.XXXXXX)"
cleanup_harmony_tests() {
  if [[ -f "$work/data/postmaster.pid" ]]; then
    pg_ctl -D "$work/data" -m fast -w stop || return 1
  fi
  if [[ -d "$work" && "$work" == /tmp/vital-harmony-pg.?????? ]]; then
    rm -rf -- "$work"
  fi
}
trap cleanup_harmony_tests EXIT
cd "$work"
initdb -D data -U vital_local --no-locale -E UTF8 --auth-local=trust --auth-host=reject > init.log
pg_ctl -D data -o "-c listen_addresses='' -k $work -p 56490" -l server.log -w start
test -S "$work/.s.PGSQL.56490"

# Empty environment and cwd avoid loading the project's test database and service credentials.
run_harmony_test() {
  env -i PATH="$PATH" HOME="$HOME" NODE_ENV=test LOG_LEVEL=error PG_HOST="$work" PG_PORT=56490 \
    PG_USER=vital_local PG_DATABASE=postgres PG_SSL=false PG_PASSWORD=local-only \
    JWT_SECRET="$(node -p 'crypto.randomUUID()')" COOKIE_SECRET="$(node -p 'crypto.randomUUID()')" \
    ATTACHMENT_S3_BUCKET=local-test ATTACHMENT_S3_ACCESS_KEY_ID=unused ATTACHMENT_S3_SECRET_ACCESS_KEY=unused \
    "$tsx" "$1"
}
run_harmony_test "$server/src/db/migrate.ts"
run_harmony_test "$base/tests/server-flow.mts"
