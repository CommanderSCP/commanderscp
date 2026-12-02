# wait_for_demo_seed: shared by every scripts/e2e-*.sh that boots deploy/compose/docker-compose.yml
# (SCP_SEED_DEMO=true) and then logs in with the bootstrap admin's printed one-time password.
#
# WHY. With the seed on, seed.ts changes the admin's password to a scratch value, seeds over HTTP,
# then resets it to the printed one. /healthz is green throughout, so a login sent as soon as the
# service is healthy can land inside that window and get a 401. That happened on CI for
# e2e-m5.sh (#428). This waits for the line seed.ts prints AFTER the reset. "seed: demo data
# ready" is printed BEFORE the reset and is not safe to wait on.
#
# Usage: wait_for_demo_seed <name of the caller's compose command array>   e.g. wait_for_demo_seed COMPOSE
#
# Every terminal state is matched, not only success:
#   - complete: returns 0.
#   - skipped (the admin already existed, so the seed never touched the password): returns 0.
#   - failed (main.ts logs "demo seed failed" and keeps serving): exits 1. The password may
#     still be the scratch one, so nothing after this could log in.
#   - no line within the timeout: exits 1.
wait_for_demo_seed() {
  local -n _compose="$1"
  local timeout="${2:-60}" logs i
  echo "==> waiting for the demo seed to finish (SCP_SEED_DEMO=true resets the admin password last)"
  for i in $(seq 1 "$timeout"); do
    logs="$("${_compose[@]}" logs scp 2>/dev/null)"
    if printf '%s' "$logs" | grep -q "seed: complete — bootstrap admin password restored to the value printed at startup"; then
      echo "demo seed complete (after ${i}s)"
      return 0
    fi
    if printf '%s' "$logs" | grep -q "skipping demo-data login step"; then
      echo "demo seed skipped: the admin already existed, so its password was never changed"
      return 0
    fi
    if printf '%s' "$logs" | grep -q "demo seed failed"; then
      echo "demo seed FAILED; the admin password may still be seed.ts's scratch value" >&2
      exit 1
    fi
    sleep 1
  done
  echo "demo seed did not finish within ${timeout}s" >&2
  exit 1
}
