#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EVIDENCE_DIR="${BACKFILL_BROWSER_EVIDENCE:-$ROOT/tmp/browser-evidence}"
MANIFEST="$EVIDENCE_DIR/manifest.json"
SERVER_LOG="$EVIDENCE_DIR/server.log"

mkdir -p "$EVIDENCE_DIR"

export MIX_ENV=test
export ECTO_POOL_SIZE="${BACKFILL_BROWSER_POOL_SIZE:-20}"
export BACKFILL_APP_URL="${BACKFILL_APP_URL:-http://localhost:4002}"
export BACKFILL_BROWSER_MANIFEST="$MANIFEST"
export BACKFILL_BROWSER_ARTIFACTS="$EVIDENCE_DIR/artifacts"
export BACKFILL_BROWSER_REPORT="$EVIDENCE_DIR/report"

# app.config is shared by the browser fixture tasks, asset tools and Phoenix.
browser_mix=(mix)
if [[ "${BACKFILL_PR_PRECOMPILED:-}" == true ]]; then
  browser_mix+=(do app.config --no-compile +)
fi

cleanup() {
  if [[ -n "${SERVER_PID:-}" ]]; then
    kill "$SERVER_PID" >/dev/null 2>&1 || true
    wait "$SERVER_PID" >/dev/null 2>&1 || true
  fi

  if [[ -f "$MANIFEST" ]]; then
    "${browser_mix[@]}" backfill.browser.cleanup --manifest "$MANIFEST" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

cd "$ROOT"
"${browser_mix[@]}" backfill.browser.prepare --output "$MANIFEST"
"${browser_mix[@]}" assets.build
"${browser_mix[@]}" phx.server >"$SERVER_LOG" 2>&1 &
SERVER_PID=$!

for _attempt in $(seq 1 60); do
  if curl --fail --silent "$BACKFILL_APP_URL/ready" >/dev/null; then
    break
  fi
  sleep 1
done

curl --fail --silent "$BACKFILL_APP_URL/ready" >/dev/null
pnpm --dir apps/backfill_app/assets exec playwright test "$@"
"${browser_mix[@]}" backfill.browser.verify --manifest "$MANIFEST" --evidence "$EVIDENCE_DIR/post-browser"
