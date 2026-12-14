#!/usr/bin/env bash
# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only
set -euo pipefail

qualification_dir="$(cd "$(dirname "$0")" && pwd)"
foundation="$(cd "${BACKFILL_PATH:-$qualification_dir/../../..}" && pwd)"
connector="$(cd "$qualification_dir/.." && pwd)"

if [[ -n "${BACKFILL_QONTO_QUALIFICATION_DIR:-}" ]]; then
  mkdir -p "$BACKFILL_QONTO_QUALIFICATION_DIR"
  assembly_dir="$(cd "$BACKFILL_QONTO_QUALIFICATION_DIR" && pwd)"
else
  assembly_dir="$(mktemp -d "${TMPDIR:-/tmp}/backfill-qonto-qualification.XXXXXX")"
fi

case "$assembly_dir/" in
  "$foundation/"*)
    echo "Qualification assembly must be outside the Backfill checkout." >&2
    exit 2
    ;;
esac

mkdir -p "$assembly_dir/instance"
cp "$qualification_dir/mix.exs" "$qualification_dir/.formatter.exs" "$assembly_dir/instance/"
cp -R "$qualification_dir/config" "$qualification_dir/test" "$assembly_dir/instance/"
cp "$foundation/mix.lock" "$assembly_dir/instance/mix.lock"
cp "$foundation/.tool-versions" "$assembly_dir/instance/.tool-versions"

if [[ ! -f "$assembly_dir/database-name" ]]; then
  printf 'backfill_qonto_%s_%s\n' "$(date +%Y%m%d_%H%M%S)" "$$" > "$assembly_dir/database-name"
fi

export DB_NAME
DB_NAME="$(cat "$assembly_dir/database-name")"
if [[ ! "$DB_NAME" =~ ^backfill_qonto_[a-zA-Z0-9_]+$ || ${#DB_NAME} -gt 63 ]]; then
  echo "Qualification database name must use the dedicated backfill_qonto_ prefix." >&2
  exit 2
fi

export BACKFILL_PATH="$foundation"
export BACKFILL_CONNECTOR_PATH="$connector"
export BACKFILL_REVISION
BACKFILL_REVISION="$(git -C "$foundation" rev-parse HEAD)"
export MIX_ENV=test
# Clé de chiffrement de test, la même que celle du Makefile.
export CREDENTIALS_KEY="${CREDENTIALS_KEY:-amFydmlzLWNpLWNsZS1kZS10ZXN0LTAxMjM0NTY3ODk=}"
export MIX_BUILD_PATH="$assembly_dir/instance/_build"
export MIX_DEPS_PATH="$assembly_dir/instance/deps"

cd "$assembly_dir/instance"
if [[ -n "${BACKFILL_DEPS_CACHE:-}" ]]; then
  dependency_cache="$(cd "$BACKFILL_DEPS_CACHE" && pwd -P)"
  if [[ ! -e deps && ! -L deps ]]; then
    ln -s "$dependency_cache" deps
  elif [[ "$(cd deps && pwd -P)" != "$dependency_cache" ]]; then
    echo "This assembly already uses a different dependency cache." >&2
    exit 2
  fi
else
  mix deps.get
fi

printf 'foundation_revision=%s\ndatabase=%s\nresult=running\n' \
  "$BACKFILL_REVISION" "$DB_NAME" > "$assembly_dir/evidence.txt"
{
  mix format --check-formatted
  mix format --check-formatted --dot-formatter "$connector/.formatter.exs" \
    "$connector/mix.exs" "$connector/lib/**/*.{ex,exs}" "$connector/test/**/*.{ex,exs}"
  mix compile --warnings-as-errors
  mix ecto.create -r Backfill.Repo --no-compile --quiet
  mix ecto.migrate -r Backfill.Repo --no-compile --quiet
  mix test --warnings-as-errors "$@"
} 2>&1 | tee "$assembly_dir/qualification.log"

printf 'foundation_revision=%s\ndatabase=%s\nresult=passed\n' \
  "$BACKFILL_REVISION" "$DB_NAME" > "$assembly_dir/evidence.txt"
echo "Qonto package and persisted import qualification passed."
echo "Evidence and retained build: $assembly_dir"
echo "Dedicated qualification database (retained for inspection): $DB_NAME"
