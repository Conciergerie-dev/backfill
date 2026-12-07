#!/usr/bin/env bash
# Disposable schema-changing images for upgrade rehearsals, never a publication baseline.
set -euo pipefail
umask 077
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
candidate_image=${1:?Usage: scripts/qualify_upgrade_fixture.sh CANDIDATE_IMAGE [SOURCE_REVISION]}
source_revision=$(git -C "$root" rev-parse --verify "${2:-origin/main}^{commit}")
engine=${CONTAINER_ENGINE:-docker}
registry_port=${BACKFILL_QUALIFICATION_REGISTRY_PORT:-5001}
registry="backfill-qualification-registry-$$-$RANDOM"
repository="localhost:$registry_port/backfill-qualification"
work=$(mktemp -d)
cleanup() {
  "$engine" rm -f "$registry" >/dev/null 2>&1 || true
  rm -rf -- "$work"
}
trap cleanup EXIT
"$engine" run -d --name "$registry" -p "127.0.0.1:$registry_port:5000" docker.io/library/registry:2 >/dev/null
for _ in {1..30}; do
  if curl --fail --silent "http://localhost:$registry_port/v2/" >/dev/null; then break; fi
  sleep 1
done
curl --fail --silent "http://localhost:$registry_port/v2/" >/dev/null
revision=$(git -C "$root" rev-parse HEAD)
mkdir -p "$work/source-tree" "$work/build" "$work/package/ops" "$work/package/apps/backfill_core/lib/backfill/release"
git -C "$root" archive "$source_revision" | tar -xf - -C "$work/source-tree"
source_version=$(cat "$work/source-tree/VERSION")
if [[ -n ${BACKFILL_QUALIFIED_SOURCE_IMAGE:-} ]]; then
  actual_revision=$("$engine" image inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$BACKFILL_QUALIFIED_SOURCE_IMAGE")
  if [[ "$actual_revision" != "$source_revision" ]]; then
    echo "Source image revision does not match the requested upgrade origin" >&2
    exit 1
  fi
  "$engine" tag "$BACKFILL_QUALIFIED_SOURCE_IMAGE" "$repository:source"
else
  "$engine" build --build-arg "VERSION=$source_version" --build-arg "GIT_REVISION=$source_revision" \
  -t "$repository:source" "$work/source-tree"
fi
for name in .env.example Caddyfile README.md backfill backfill.py release_contract.py recovery preflight.sh docker-compose.prod.yml upgrade_snapshot.exs demo.exs; do
  cp "$root/ops/$name" "$work/package/ops/"
done
cp "$root/apps/backfill_core/lib/backfill/release/upgrade.ex" "$work/package/apps/backfill_core/lib/backfill/release/"

# These migrations exist only inside temporary derived images. They never enter
# the production migration directory or the supported-public-origin manifest.
cat > "$work/build/99990101000000_qualification_schema.exs" <<'ELIXIR'
defmodule Backfill.Repo.Migrations.QualificationSchema do
  use Ecto.Migration

  def change do
    create table(:backfill_upgrade_qualification, primary_key: false) do
      add :evidence, :text, null: false
    end

    execute "INSERT INTO backfill_upgrade_qualification VALUES ('real schema transition')",
            "DELETE FROM backfill_upgrade_qualification"
  end
end
ELIXIR
cat > "$work/build/99990101000001_qualification_failure.exs" <<'ELIXIR'
defmodule Backfill.Repo.Migrations.QualificationFailure do
  use Ecto.Migration

  def up do
    execute "CREATE TABLE backfill_failed_qualification (evidence text)"
    flush()
    raise "Deliberate qualification migration failure after the preceding migration committed"
  end
end
ELIXIR
cat > "$work/build/recompute_identity.sh" <<'SHELL'
#!/bin/bash
set -euo pipefail
# Match Mix's sorted relative-path/NUL/content/NUL release identity algorithm.
find -L /app -type f ! -path /app/release.sha256 -printf '%P\0' |
  LC_ALL=C sort -z |
  xargs -0 -r sh -c 'for path do printf "%s\0" "$path"; cat "/app/$path"; printf "\0"; done' sh |
  sha256sum | sed 's/^/sha256:/; s/  -$//' > /tmp/new-release.sha256
mv /tmp/new-release.sha256 /app/release.sha256
SHELL
cat > "$work/build/Dockerfile" <<'DOCKER'
ARG CANDIDATE_IMAGE
FROM ${CANDIDATE_IMAGE} AS candidate
USER root
ARG FIXTURE_VERSION
ARG GIT_REVISION
LABEL org.opencontainers.image.version=${FIXTURE_VERSION}
LABEL org.opencontainers.image.revision=${GIT_REVISION}
COPY 99990101000000_qualification_schema.exs /tmp/99990101000000_qualification_schema.exs
COPY recompute_identity.sh /tmp/recompute_identity.sh
RUN cp /tmp/99990101000000_qualification_schema.exs /app/lib/backfill_core-*/priv/repo/migrations/ && \
    chmod 0644 /app/lib/backfill_core-*/priv/repo/migrations/99990101000000_qualification_schema.exs && \
    rm /tmp/99990101000000_qualification_schema.exs && \
    bash /tmp/recompute_identity.sh
USER nobody

FROM candidate AS failure
USER root
ARG FAILURE_VERSION
LABEL org.opencontainers.image.version=${FAILURE_VERSION}
COPY 99990101000001_qualification_failure.exs /tmp/99990101000001_qualification_failure.exs
RUN cp /tmp/99990101000001_qualification_failure.exs /app/lib/backfill_core-*/priv/repo/migrations/ && \
    chmod 0644 /app/lib/backfill_core-*/priv/repo/migrations/99990101000001_qualification_failure.exs && \
    rm /tmp/99990101000001_qualification_failure.exs && \
    bash /tmp/recompute_identity.sh
USER nobody
DOCKER

"$engine" build --target candidate --build-arg "CANDIDATE_IMAGE=$candidate_image" \
  --build-arg FIXTURE_VERSION=9999.0.0-qualification.1 --build-arg "GIT_REVISION=$revision" \
  -t "$repository:candidate" "$work/build"
"$engine" build --target failure --build-arg "CANDIDATE_IMAGE=$candidate_image" \
  --build-arg FIXTURE_VERSION=9999.0.0-qualification.1 \
  --build-arg FAILURE_VERSION=9999.0.0-qualification.2 --build-arg "GIT_REVISION=$revision" \
  -t "$repository:failure" "$work/build"
for variant in source candidate failure; do
  if [[ $engine == podman ]]; then
    # Only the disposable loopback registry uses plain HTTP; never alter host policy.
    "$engine" push --tls-verify=false "$repository:$variant"
  else
    "$engine" push "$repository:$variant"
  fi
  # Podman may retain older local manifest digests after converting a push. Read
  # the registry's immutable identity, then cache that exact reference for rollback.
  # Accept indexes too: Docker provenance adds an index even for one platform.
  curl --fail --silent --show-error -D "$work/manifest-headers" \
    -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
    "http://localhost:$registry_port/v2/backfill-qualification/manifests/$variant" -o /dev/null
  remote_digest=$(python3 - "$work/manifest-headers" <<'PY'
import pathlib, re, sys
headers = pathlib.Path(sys.argv[1]).read_text()
match = re.search(r"(?im)^docker-content-digest:\s*(sha256:[0-9a-f]{64})\s*$", headers)
assert match, "Registry did not return its manifest digest"
print(match.group(1))
PY
  )
  image="$repository@$remote_digest"
  if [[ $engine == podman ]]; then
    "$engine" pull --tls-verify=false "$image"
  else
    "$engine" pull "$image"
  fi
  digest=$("$engine" run --rm --entrypoint cat "$image" /app/release.sha256)
  extra=()
  package="$work/package"
  package_revision=$revision
  case "$variant" in
    source) version=$source_version; package="$work/source-tree"; package_revision=$source_revision ;;
    candidate) version=9999.0.0-qualification.1; extra=(--upgrade-from "$work/source/release.json") ;;
    failure) version=9999.0.0-qualification.2; extra=(--upgrade-from "$work/source/release.json") ;;
  esac
  printf '%s\n' "$version" > "$package/VERSION"
  python3 "$root/scripts/package_release.py" --allow-local --root "$package" --output "$work/$variant" \
    --image "$image" --release-digest "$digest" --git-revision "$package_revision" "${extra[@]}"
done
BACKFILL_QUALIFICATION_SCHEMA_TABLE=backfill_upgrade_qualification \
  BACKFILL_QUALIFICATION_REGISTRY_CONTAINER="$registry" \
  "$root/scripts/qualify_upgrade.sh" "$work/source" "$work/candidate" "$work/failure"
