#!/usr/bin/env bash
set -euo pipefail
umask 077
tools_dir=$(cd -- "$(dirname -- "$0")" && pwd)
installation=${BACKFILL_HOME:-$tools_dir}
if [[ ${BACKFILL_LOCK_HELD:-} != 1 ]]; then
  mkdir -p "$installation/.backfill"
  exec 9>"$installation/.backfill/lock"
  flock -n 9 || { echo 'Another maintenance command is running.' >&2; exit 1; }
fi
active=${BACKFILL_ACTIVE_DIR:-}
project=${COMPOSE_PROJECT_NAME:-}
engine=${CONTAINER_ENGINE:-docker}
if [[ -z $active && -f "$installation/.backfill/state.json" ]]; then
  active=$(python3 -c 'import json,sys; state=json.load(open(sys.argv[1])); assert state["format_version"] == 1, "Unsupported installation state"; print(state["active"]["directory"])' "$installation/.backfill/state.json")
  project=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["active"]["project"])' "$installation/.backfill/state.json")
  engine=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["active"]["engine"])' "$installation/.backfill/state.json")
fi
cd -- "${active:-$installation}"
[[ $engine == docker || $engine == podman ]] || { echo 'CONTAINER_ENGINE must be docker or podman.' >&2; exit 1; }
unset COMPOSE_FILE COMPOSE_PROFILES COMPOSE_PROJECT_NAME
# Compose otherwise gives inherited shell values priority over the saved .env.
while IFS= read -r line || [[ -n $line ]]; do
  if [[ $line =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*= ]]; then
    name=${BASH_REMATCH[2]}
    if [[ $name =~ ^(BACKFILL_|POSTGRES_PASSWORD$|POOL_SIZE$|SECRET_KEY_BASE$|CREDENTIALS_KEY$|POSTMARK_|SMTP_|ANTHROPIC_|MISTRAL_|STRIPE_|SENTRY_) ]]; then
      unset "$name"
    fi
  fi
done < .env
compose=("$engine" compose --profile operations --env-file .env -f docker-compose.prod.yml)
if [[ -n $project ]]; then compose+=(--project-name "$project"); fi
"${compose[@]}" run --rm -T --no-deps app bin/backfill eval 'Backfill.Release.preflight()'
