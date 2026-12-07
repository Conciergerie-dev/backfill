#!/usr/bin/env bash
# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "Usage: $0 /path/to/backfill-revision-a [/path/to/compatible-revision-b]" >&2
  exit 2
fi

example_dir="$(cd "$(dirname "$0")" && pwd)"
foundation_a="$(cd "$1" && pwd)"
foundation_b="$(cd "${2:-$1}" && pwd)"
revision_a="$(git -C "$foundation_a" rev-parse HEAD)"
revision_b="$(git -C "$foundation_b" rev-parse HEAD)"

if [[ $# -eq 2 && "$revision_a" == "$revision_b" ]]; then
  echo "Upgrade qualification requires two distinct compatible foundation revisions." >&2
  exit 2
fi

for foundation in "$foundation_a" "$foundation_b"; do
  if ! git -C "$foundation" diff --quiet HEAD -- apps config packages/connector-sdk connectors mix.exs mix.lock ||
     [[ -n "$(git -C "$foundation" ls-files --others --exclude-standard -- apps config packages/connector-sdk connectors mix.exs mix.lock)" ]]; then
    echo "Qualification requires committed foundation source: $foundation" >&2
    exit 2
  fi
done

assembly_dir="$(mktemp -d "${TMPDIR:-/tmp}/backfill-connector-assembly.XXXXXX")"
cp -R "$foundation_a/connectors/example/instance" "$assembly_dir/instance"
cp "$example_dir/instance/scripts/qualify.exs" "$assembly_dir/instance/scripts/"
cp -R "$foundation_a/connectors/example/connector" "$assembly_dir/connector"
cp "$foundation_a/mix.lock" "$assembly_dir/instance/mix.lock"
cp "$foundation_a/.tool-versions" "$assembly_dir/instance/.tool-versions"

export BACKFILL_PATH="$foundation_a"
export BACKFILL_REVISION="$revision_a"
export BACKFILL_CONNECTOR_PATH="$assembly_dir/connector"
export MIX_ENV=test
export DB_NAME="backfill_connector_$(date +%Y%m%d_%H%M%S)_$$"

cd "$assembly_dir/instance"
# A local dependency cache is optional; ordinary installs use mix deps.get.
if [[ -n "${BACKFILL_DEPS_CACHE:-}" ]]; then
  cp -R "$BACKFILL_DEPS_CACHE" deps
fi
mix deps.get --check-locked

mix compile --warnings-as-errors
mix ecto.create -r Backfill.Repo --no-compile --quiet
mix ecto.migrate -r Backfill.Repo --no-compile --quiet
mix run --no-compile --no-start scripts/qualify.exs init "$assembly_dir/evidence.json"

# Switch the consumer and connector declarations to the versions owned by
# the selected target. Preserve the database and the evidence from stage one.
cp "$foundation_b/connectors/example/instance/mix.exs" "$assembly_dir/instance/"
cp "$foundation_b/mix.lock" "$assembly_dir/instance/mix.lock"
export BACKFILL_SDK_EXTRACTION=false
if [[ ! -d "$foundation_a/packages/connector-sdk" && -d "$foundation_b/packages/connector-sdk" ]]; then
  # Only the package dependency declaration changes at this boundary. Reject
  # unrelated changes to provider behavior or fixtures in the upgrade rehearsal.
  for part in lib priv; do
    diff -qr "$assembly_dir/connector/$part" "$foundation_b/connectors/example/connector/$part"
  done
  cp -R "$foundation_b/connectors/example/connector" "$assembly_dir/connector-next"
  export BACKFILL_CONNECTOR_PATH="$assembly_dir/connector-next"
  export BACKFILL_SDK_EXTRACTION=true
fi
export BACKFILL_PATH="$foundation_b"
export BACKFILL_REVISION="$revision_b"
mix deps.get --check-locked
mix compile --warnings-as-errors
mix ecto.migrate -r Backfill.Repo --no-compile --quiet
mix run --no-compile --no-start scripts/qualify.exs resume "$assembly_dir/evidence.json"
mix run --no-compile --no-start scripts/qualify.exs replay "$assembly_dir/evidence.json"
mix release backfill --no-compile --overwrite
env -u BACKFILL_PATH -u BACKFILL_CONNECTOR_PATH -u BACKFILL_REVISION \
  _build/test/rel/backfill/bin/backfill eval '
  {:ok, registrations} = Backfill.Connectors.Registry.configured()
  {:ok, _registration} = Backfill.Connectors.Registry.fetch(registrations, "example_bank")
  true = String.starts_with?(to_string(:code.which(ExampleBank)), System.fetch_env!("RELEASE_ROOT"))
  IO.puts("Separate connector is present and explicitly registered in the assembled release")
'

if [[ $# -eq 2 ]]; then
  echo "Compatible foundation upgrade passed: $revision_a -> $revision_b"
else
  echo "Same-revision rebuild passed; this does not qualify a two-revision upgrade."
fi
echo "Evidence and release: $assembly_dir"
echo "Dedicated qualification database (retained for inspection): $DB_NAME"
