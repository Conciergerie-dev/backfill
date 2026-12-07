#!/usr/bin/env bash
# Exercise shipped artifacts against disposable synthetic books. Never publish them.
set -euo pipefail
umask 077
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
source "$root/scripts/qualification/postings.sh"
# Synthetic installations must not inherit the developer's keys or live providers.
while IFS='=' read -r name _; do
  if [[ $name =~ ^[A-Z][A-Z0-9_]+$ ]]; then unset "$name"; fi
done < "$root/ops/.env.example"
source_release=$(realpath "${1:?Usage: scripts/qualify_upgrade.sh SOURCE_RELEASE_DIR CANDIDATE_RELEASE_DIR [FAILURE_RELEASE_DIR]}")
candidate_release=$(realpath "${2:?Supply the exact candidate release artifacts}")
failure_release=${3:-}
if [[ -n $failure_release ]]; then failure_release=$(realpath "$failure_release"); fi
engine=${CONTAINER_ENGINE:-docker}
port=${BACKFILL_QUALIFICATION_PORT:-4491}
work=$(mktemp -d)
installation="$work/installation"
project="backfill-upgrade-$$-$RANDOM"
mkdir "$installation"
export CONTAINER_ENGINE=$engine
export COMPOSE_PROJECT_NAME=$project
for tool in age age-keygen python3 curl openssl; do command -v "$tool" >/dev/null; done

cleanup() {
  # Restore creates other projects. Delete only project names recorded by this run.
  python3 - "$installation/.backfill/state.json" "$project" <<'PY' > "$work/projects"
import json, pathlib, sys
projects = {sys.argv[2]}
def visit(value):
    if isinstance(value, dict):
        if isinstance(value.get("project"), str):
            projects.add(value["project"])
        for child in value.values():
            visit(child)
    elif isinstance(value, list):
        for child in value:
            visit(child)
state = pathlib.Path(sys.argv[1])
if state.exists():
    visit(json.loads(state.read_text()))
for name in sorted(projects):
    print(name)
PY
  if [[ -f $work/seen-projects ]]; then cat "$work/seen-projects" >> "$work/projects"; fi
  while IFS= read -r name; do
    [[ -n $name ]] || continue
    containers=$("$engine" ps -aq --filter "label=com.docker.compose.project=$name")
    if [[ -n $containers ]]; then
      while IFS= read -r id; do "$engine" rm -f "$id" >/dev/null 2>&1 || true; done <<< "$containers"
    fi
    for kind in volume network; do
      while IFS= read -r id; do
        [[ -z $id ]] || "$engine" "$kind" rm "$id" >/dev/null 2>&1 || true
      done < <("$engine" "$kind" ls -q --filter "label=com.docker.compose.project=$name")
    done
  done < "$work/projects"
  if [[ ${BACKFILL_KEEP_QUALIFICATION:-0} == 1 ]]; then
    echo "Qualification evidence: $work"
  else
    rm -rf -- "$work"
  fi
}
trap cleanup EXIT

python3 - "$source_release" "$candidate_release" "$installation" <<'PY'
import hashlib, json, pathlib, shutil, sys, tarfile
source, candidate, destination = map(pathlib.Path, sys.argv[1:])
old = json.loads((source / "release.json").read_text())
new = json.loads((candidate / "release.json").read_text())
assert old["version"] != new["version"], "Qualification requires different release versions"
assert old["image"] != new["image"], "Qualification requires different immutable images"
assert old["release_digest"] != new["release_digest"], "Qualification requires different release contents"
archive = source / "backfill-ops.tar.gz"
assert hashlib.sha256(archive.read_bytes()).hexdigest() == old["ops_sha256"]
with tarfile.open(archive) as bundle:
    for member in bundle.getmembers():
        path = pathlib.PurePosixPath(member.name)
        assert not path.is_absolute() and ".." not in path.parts
        assert member.isfile() or member.isdir(), "Only ordinary bundle files are supported"
    bundle.extractall(destination, filter="data")
shutil.copyfile(source / "release.json", destination / "release.json")
PY

active() {
  python3 - "$installation/.backfill/state.json" "$1" <<'PY'
import json, sys
print(json.load(open(sys.argv[1]))["active"][sys.argv[2]])
PY
}

compose() {
  local directory current_project
  directory=$(active directory)
  current_project=$(active project)
  printf '%s\n' "$current_project" >> "$work/seen-projects"
  "$engine" compose --profile operations --env-file "$directory/.env" \
    -f "$directory/docker-compose.prod.yml" -p "$current_project" "$@"
}

wait_ready() {
  local ready=false
  for _ in {1..90}; do
    if curl --fail --silent "http://localhost:$port/ready" >/dev/null; then ready=true; break; fi
    sleep 1
  done
  [[ $ready == true ]] || { compose logs app; return 1; }
}

capture_books() {
  # Stable business columns verify UUIDs, uncoded accounts, ciphertext and cursor progress.
  compose exec -T db psql -U postgres -d backfill -At -v ON_ERROR_STOP=1 <<'SQL' > "$1"
SELECT 'tenants:' || coalesce(json_agg(t ORDER BY id)::text, '[]') FROM
  (SELECT id, name, slug, functional_currency FROM tenants) t;
SELECT 'accounts:' || coalesce(json_agg(t ORDER BY id)::text, '[]') FROM
  (SELECT id, tenant_id, code, name, slot FROM finance_accounts) t;
SELECT 'lines:' || coalesce(json_agg(t ORDER BY id)::text, '[]') FROM
  (SELECT id, tenant_id, account_id, functional_debit_amount, functional_credit_amount FROM finance_journal_entry_lines) t;
SELECT 'cursors:' || coalesce(json_agg(t ORDER BY id)::text, '[]') FROM
  (SELECT id, tenant_id, connection_id, cursor_value, state FROM tenant_sync_cursors) t;
SELECT 'secrets:' || coalesce(json_agg(t ORDER BY id)::text, '[]') FROM
  (SELECT id, tenant_id, md5(encrypted_value::text) AS ciphertext FROM tenant_secrets) t;
SET ROLE backfill_app;
SELECT 'rls:' || count(*) FROM finance_accounts;
SQL
  [[ $(tail -n 1 "$1") == rls:0 ]]
}

capture_files() {
  compose run --rm -T --no-deps app sh -c \
    'find /data/storage /data/exports -type f -exec sha256sum {} \; | sort; sha256sum /data/qualification.json' > "$1"
}

check_attachment_download() {
  local attachment_url
  compose exec -T app cat /data/qualification.json > "$work/fixture.json"
  attachment_url=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["attachment_url"])' "$work/fixture.json")
  curl --fail --silent --show-error "http://localhost:$port$attachment_url" > "$work/download.txt"
  printf 'synthetic receipt\n' > "$work/expected-receipt.txt"
  cmp "$work/download.txt" "$work/expected-receipt.txt"
}

check_schema() {
  local expected=$1
  if [[ -n ${BACKFILL_QUALIFICATION_SCHEMA_TABLE:-} ]]; then
    [[ $BACKFILL_QUALIFICATION_SCHEMA_TABLE =~ ^[a-z_]+$ ]]
    actual=$(compose exec -T db psql -U postgres -d backfill -Atc \
      "SELECT count(*) FROM pg_tables WHERE schemaname='public' AND tablename='$BACKFILL_QUALIFICATION_SCHEMA_TABLE'")
    [[ $actual == "$expected" ]]
  fi
}

source_image=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["image"])' "$source_release/release.json")
source_digest=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["release_digest"])' "$source_release/release.json")
candidate_version=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$candidate_release/release.json")
candidate_digest=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["release_digest"])' "$candidate_release/release.json")
"$installation/backfill" configure "$source_image"
printf 'BACKFILL_PORT=%s\nBACKFILL_PUBLIC_URL=http://localhost:%s\n' "$port" "$port" >> "$installation/.env"
"$installation/backfill" initialize
"$installation/backfill" start
wait_ready
openssl rand -base64 24 > "$work/password"
compose exec -T app sh -c 'umask 077; cat > /tmp/owner-password' < "$work/password"
compose exec -T app bin/backfill rpc 'Backfill.Release.owner_bootstrap(email: "owner@example.com", company_name: "Synthetic Books", password_file: "/tmp/owner-password")'
compose exec -T app rm /tmp/owner-password
compose exec -T app sh -c 'cat > /tmp/qualification.exs' < "$root/ops/qualification/seed.exs"
compose exec -T app bin/backfill rpc 'Code.eval_file("/tmp/qualification.exs")'
wait_for_qualification_postings compose
compose exec -T app bin/backfill rpc 'user = Backfill.Accounts.get_user_by_email("owner@example.com"); report = Backfill.Ledger.Reports.TrialBalance.generate(user.default_tenant_id, ~D[2026-06-30]); true = report.balanced?; true = Decimal.equal?(report.totals.debits, "2400"); true = Enum.any?(report.rows, &(is_nil(&1.account_code) and not is_nil(&1.account_id))); IO.puts("Balanced synthetic trial balance, including uncoded UUID account: 2400.00")'
check_attachment_download
capture_books "$work/before-books"
capture_files "$work/before-files"
check_schema 0

upgrade=("$installation/backfill" upgrade)
if ! BACKFILL_RELEASE_DIR="$candidate_release" "${upgrade[@]}" "$candidate_version" --dry-run > "$work/source-dry-run" 2>&1; then
  cat "$work/source-dry-run" >&2
  grep -Fxq 'Backfill: This release changes the deployment recipe; follow its maintenance notes.' "$work/source-dry-run"
  # Retry the recipe check with the verified candidate tools. Leave the source
  # tools in place for checkpoints and rollback.
  (cd "$candidate_release" && python3 -c 'import json; print(json.load(open("release.json"))["ops_sha256"], " backfill-ops.tar.gz")' | sha256sum --check)
  "$installation/backfill" archive-extract "$candidate_release/backfill-ops.tar.gz" "$work/candidate-tools"
  upgrade=(env "BACKFILL_HOME=$installation" python3 "$work/candidate-tools/backfill.py" upgrade)
fi
BACKFILL_RELEASE_DIR="$candidate_release" "${upgrade[@]}" "$candidate_version" --dry-run
wait_ready

if [[ -n $failure_release ]]; then
  failure_version=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$failure_release/release.json")
  if BACKFILL_RELEASE_DIR="$failure_release" "${upgrade[@]}" "$failure_version" > "$work/failed-upgrade.log" 2>&1; then
    echo 'Expected the deliberately failing migration to fail.' >&2
    exit 1
  fi
  cat "$work/failed-upgrade.log"
  python3 - "$work/failed-upgrade.log" <<'PY'
import pathlib, sys
assert "Deliberate qualification migration failure" in pathlib.Path(sys.argv[1]).read_text(), "The failing migration was never reached"
PY
  # Before-start failure must restore into another project and return service automatically.
  wait_ready
  [[ $(active image) == "$source_image" ]]
  [[ $(active project) != "$project" ]]
  [[ $(compose exec -T app cat /app/release.sha256) == "$source_digest" ]]
  check_attachment_download
  capture_books "$work/recovered-books"
  capture_files "$work/recovered-files"
  cmp "$work/before-books" "$work/recovered-books"
  cmp "$work/before-files" "$work/recovered-files"
  check_schema 0
fi

BACKFILL_RELEASE_DIR="$candidate_release" "${upgrade[@]}" "$candidate_version"
wait_ready
[[ $(compose exec -T app cat /app/release.sha256) == "$candidate_digest" ]]
check_attachment_download
"$installation/backfill" status --json > "$work/upgraded-state.json"
capture_books "$work/upgraded-books"
capture_files "$work/upgraded-files"
cmp "$work/before-books" "$work/upgraded-books"
cmp "$work/before-files" "$work/upgraded-files"
check_schema 1
BACKFILL_RELEASE_DIR="$candidate_release" "$installation/backfill" upgrade "$candidate_version"

# A live candidate can write locally and cause a side effect outside the backup.
compose exec -T app bin/backfill rpc 'user = Backfill.Accounts.get_user_by_email("owner@example.com"); {:ok, tenant} = Backfill.Tenants.get_tenant(user.default_tenant_id); {:ok, membership} = Backfill.Accounts.get_tenant_user_for_user_and_tenant(user.id, tenant.id); actor = Backfill.Actor.new(user, tenant, membership); {:ok, _} = Backfill.Tenants.update_tenant(tenant, %{name: "After upgrade write"}, actor: actor); File.write!("/data/after-upgrade.txt", "Retain this displaced state\n")'
printf 'Simulated provider receipt after candidate startup; reconcile before restart.\n' > "$work/provider-receipt"
retained_directory=$(active directory)
retained_project=$(active project)
printf '%s\n' "$retained_project" >> "$work/seen-projects"
cp "$retained_directory/.env" "$work/retained.env"
cp "$retained_directory/docker-compose.prod.yml" "$work/retained-compose.yml"

# No terminal means no authority to discard writes. The candidate must keep serving.
if "$installation/backfill" rollback </dev/null; then
  echo 'Unattended rollback incorrectly skipped confirmation.' >&2
  exit 1
fi
wait_ready
# Rollback has no download source: exercise cached artifacts only.
if [[ -n ${BACKFILL_QUALIFICATION_REGISTRY_CONTAINER:-} ]]; then
  "$engine" stop "$BACKFILL_QUALIFICATION_REGISTRY_CONTAINER" >/dev/null
fi
BACKFILL_RELEASE_DIR="$work/unavailable-release" python3 - "$installation/backfill" "$work/rollback.log" <<'PY'
import errno, os, pathlib, pty, select, signal, sys, time
pid, terminal = pty.fork()
if pid == 0:
    os.execv(sys.argv[1], [sys.argv[1], "rollback"])
output = bytearray()
sent = False
deadline = time.monotonic() + 600
while time.monotonic() < deadline:
    readable, _, _ = select.select([terminal], [], [], 1)
    if readable:
        try:
            chunk = os.read(terminal, 65536)
        except OSError as error:
            if error.errno != errno.EIO:
                raise
            break
        if not chunk:
            break
        output.extend(chunk)
        os.write(1, chunk)
        if not sent and b"rollback" in output.lower() and b"confirm" in output.lower():
            os.write(terminal, b"rollback\n")
            sent = True
else:
    os.kill(pid, signal.SIGTERM)
    raise SystemExit("Timed out waiting for rollback")
_, status = os.waitpid(pid, 0)
pathlib.Path(sys.argv[2]).write_bytes(output)
assert sent, "No explicit rollback confirmation appeared"
assert os.waitstatus_to_exitcode(status) == 0, "Confirmed rollback failed"
assert b"provider" in output.lower(), "Rollback must warn about external provider activity"
assert b"stopped" in output.lower(), "Rollback must explain the stopped outcome"
PY

[[ $(active image) == "$source_image" ]]
cmp "$installation/docker-compose.prod.yml" "$(active directory)/docker-compose.prod.yml"
cmp "$installation/backfill.py" "$(active bundle)/backfill.py"
[[ -z $(compose ps -q --status running app) ]]
if curl --fail --silent "http://localhost:$port/ready" >/dev/null; then
  echo 'Rollback restarted the application before review.' >&2
  exit 1
fi
capture_books "$work/restored-books"
capture_files "$work/restored-files"
cmp "$work/before-books" "$work/restored-books"
cmp "$work/before-files" "$work/restored-files"
check_schema 0
compose run --rm -T --no-deps app test ! -e /data/after-upgrade.txt
[[ -s $work/provider-receipt ]]
"$engine" compose --profile operations --env-file "$work/retained.env" -f "$work/retained-compose.yml" \
  -p "$retained_project" run --rm -T --no-deps app cat /data/after-upgrade.txt
[[ $("$engine" compose --profile operations --env-file "$work/retained.env" -f "$work/retained-compose.yml" \
  -p "$retained_project" exec -T db psql -U postgres -d backfill -Atc "SELECT count(*) FROM tenants WHERE name='After upgrade write'") == 1 ]]
[[ -z $("$engine" compose --env-file "$work/retained.env" -f "$work/retained-compose.yml" -p "$retained_project" ps -q --status running app) ]]
restored_project=$(active project)
"$installation/backfill" rollback </dev/null
[[ $(active project) == "$restored_project" ]]
"$installation/backfill" status
# In this disposable fixture, the external receipt was deliberately simulated and reviewed.
"$installation/backfill" start
wait_ready
[[ $(compose exec -T app cat /app/release.sha256) == "$source_digest" ]]
check_attachment_download
echo 'PASS: distinct release upgrade, UUID books, ciphertext, files, signed downloads, RLS, connector cursor, offline coordinated rollback, retained later writes, stopped review, and explicit restart.'
