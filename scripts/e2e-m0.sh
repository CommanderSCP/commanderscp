#!/usr/bin/env bash
# M0 golden path (BUILD_AND_TEST.md §8 M0 definition of done): builds the image, brings up the
# two-container compose stack, waits for health, then drives the *real* CLI against it:
#   scp login -> scp object create service --name billing -> scp object list service
# and finally asserts the object is visible through a second, independent path: a direct
# authenticated GET against the public API (not the CLI that created it).
#
# This used to curl the M0 `/ui` server-rendered stub page and grep the raw HTML for the object's
# name. Step 4 retired that stub in favor of the real Web UI SPA served at `/` (apps/server/src/
# app.ts) — a client-rendered React app, so there's no server-rendered HTML to grep for dynamic
# content anymore. `GET /api/v1/objects/service` is the direct API-level equivalent assertion.
#
# Never touches the internet beyond what `docker build`/`pnpm install` already needed.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

COMPOSE_FILE="deploy/compose/docker-compose.yml"
COMPOSE=(docker compose -f "$COMPOSE_FILE")
BASE_URL="http://localhost:8080"
CLI_CONFIG_DIR="$(mktemp -d)"
CLI_BIN=(node "$ROOT_DIR/packages/cli/dist/bin.js")

cleanup() {
  local status=$?
  if [ "$status" -ne 0 ]; then
    echo "--- e2e-m0.sh FAILED (exit $status) — dumping 'scp' service logs ---"
    "${COMPOSE[@]}" logs scp || true
  fi
  echo "--- tearing down compose stack ---"
  "${COMPOSE[@]}" down -v --remove-orphans || true
  rm -rf "$CLI_CONFIG_DIR"
  exit "$status"
}
trap cleanup EXIT

echo "==> ensuring the workspace (incl. @scp/cli) is built"
pnpm build

echo "==> building the scp image and starting the compose stack"
"${COMPOSE[@]}" build
"${COMPOSE[@]}" up -d

echo "==> waiting for the scp service to become healthy"
for i in $(seq 1 60); do
  if curl -fsS "$BASE_URL/healthz" >/dev/null 2>&1; then
    echo "scp is up (after ${i}s)"
    break
  fi
  if [ "$i" -eq 60 ]; then
    echo "scp did not become healthy in time" >&2
    exit 1
  fi
  sleep 1
done

source "${ROOT_DIR}/scripts/lib/wait-for-demo-seed.sh"
wait_for_demo_seed COMPOSE

echo "==> extracting the bootstrap admin one-time password from server logs"
BOOTSTRAP_LOG_LINE="$("${COMPOSE[@]}" logs scp 2>/dev/null | grep -i "one-time password" | tail -n1)"
if [ -z "$BOOTSTRAP_LOG_LINE" ]; then
  echo "could not find the bootstrap admin log line" >&2
  exit 1
fi
# Logs are pino JSON prefixed by the compose service label (e.g. "scp-1  | {...}"); parse the
# JSON properly rather than string-slicing the raw line (which still has the "}" JSON tail).
ADMIN_PASSWORD="$(node -e '
  const line = process.argv[1];
  const jsonStart = line.indexOf("{");
  const record = JSON.parse(line.slice(jsonStart));
  const match = /shown once\): (\S+)/.exec(record.msg);
  if (!match) process.exit(1);
  console.log(match[1]);
' "$BOOTSTRAP_LOG_LINE")"
if [ -z "$ADMIN_PASSWORD" ]; then
  echo "could not parse the bootstrap admin password out of: $BOOTSTRAP_LOG_LINE" >&2
  exit 1
fi
echo "bootstrap admin password extracted (redacted)"

export SCP_CONFIG_DIR="$CLI_CONFIG_DIR"
export SCP_API_URL="$BASE_URL/api/v1"

echo "==> scp login"
"${CLI_BIN[@]}" login --username admin --password "$ADMIN_PASSWORD"

# #422 re-verify — ensureBootstrapAdmin always sets mustChangePassword:true; SCP_SEED_DEMO=true's
# demo-seed login clears it temporarily but RE-ARMS it once seeding finishes (seed.ts's own
# reset-and-rearm design — the operator's real first login must still go through a genuine forced
# change). This script's own login above is exactly that "operator's real first login": clear it
# before the writes below.
source "${ROOT_DIR}/scripts/lib/clear-forced-password-change.sh"
echo "==> scp passwd (clear the forced-password-change flag)"
scp_clear_forced_password_change_via_cli CLI_BIN "$ADMIN_PASSWORD"

echo "==> scp object create service --name billing"
"${CLI_BIN[@]}" object create service --name billing

echo "==> scp object list service"
LIST_OUTPUT="$("${CLI_BIN[@]}" object list service --output json)"
echo "$LIST_OUTPUT"
if ! echo "$LIST_OUTPUT" | grep -q '"billing"'; then
  echo "FAIL: 'billing' not found in 'scp object list service' output" >&2
  exit 1
fi
echo "PASS: billing appears in 'scp object list service'"

echo "==> asserting billing is visible via a direct API call (independent of the CLI's own read)"
TOKEN="$(node -e "console.log(JSON.parse(require('fs').readFileSync(process.env.SCP_CONFIG_DIR + '/credentials.json', 'utf8')).token)")"
API_OUTPUT="$(curl -fsS -H "Authorization: Bearer $TOKEN" "$BASE_URL/api/v1/objects/service")"
if ! echo "$API_OUTPUT" | grep -q '"billing"'; then
  echo "FAIL: 'billing' not found in GET /api/v1/objects/service" >&2
  echo "$API_OUTPUT" >&2
  exit 1
fi
echo "PASS: billing appears in GET /api/v1/objects/service"

echo "==> M0 golden path e2e: ALL CHECKS PASSED"
