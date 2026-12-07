#!/usr/bin/env bash
# Developer/CI rehearsal using only synthetic data and disposable Compose projects.
set -euo pipefail
umask 077
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
source "$root/scripts/qualification/postings.sh"
# Synthetic installations must not inherit the developer's keys or live providers.
while IFS='=' read -r name _; do
  if [[ $name =~ ^[A-Z][A-Z0-9_]+$ ]]; then unset "$name"; fi
done < "$root/ops/.env.example"
image=${1:?Usage: scripts/qualify_self_hosting.sh IMAGE [RELEASE_DIRECTORY]}
release_dir=${2:-}
engine=${CONTAINER_ENGINE:-docker}
command -v age >/dev/null
command -v age-keygen >/dev/null
command -v python3 >/dev/null
work=$(mktemp -d)
project="backfill-qualification-$$-$RANDOM"
port=${BACKFILL_QUALIFICATION_PORT:-4490}
mkdir "$work/source" "$work/restore"
for target in source restore; do
  if [[ -n $release_dir ]]; then
    tar -xzf "$release_dir/backfill-ops.tar.gz" -C "$work/$target"
    cp "$release_dir/release.json" "$work/$target/"
    continue
  fi
  for name in backfill backfill.py release_contract.py recovery preflight.sh docker-compose.prod.yml upgrade_snapshot.exs demo.exs; do
    cp "$root/ops/$name" "$work/$target/"
  done
  cp "$root/VERSION" "$work/$target/VERSION"
  cp "$root/apps/backfill_core/lib/backfill/release/upgrade.ex" "$work/$target/upgrade.ex"
done
compose() {
  "$engine" compose --profile operations --env-file "$work/$1/.env" -f "$work/$1/docker-compose.prod.yml" -p "$project-$1" "${@:2}"
}
cleanup() {
  for target in source restore; do
    if [[ -f $work/$target/.env ]]; then compose "$target" down -v >/dev/null 2>&1 || true; fi
  done
  rm -rf -- "$work"
}
trap cleanup EXIT
export CONTAINER_ENGINE=$engine
export COMPOSE_PROJECT_NAME="$project-source"
if [[ -n $release_dir ]]; then
  "$work/source/backfill" configure
else
  "$work/source/backfill" configure "$image"
fi
printf 'BACKFILL_PORT=%s\nBACKFILL_PUBLIC_URL=http://localhost:%s\n' "$port" "$port" >> "$work/source/.env"
"$work/source/backfill" initialize
"$work/source/backfill" initialize
"$work/source/preflight.sh"
started_at=$SECONDS
"$work/source/backfill" start
ready=false
for _ in {1..60}; do
  if curl --fail --silent "http://localhost:$port/ready" >/dev/null; then ready=true; break; fi
  sleep 1
done
[[ $ready == true ]]
compose source exec -T app test ! -e /app/releases/COOKIE
echo "Application start-to-ready: $((SECONDS - started_at)) seconds"
openssl rand -base64 24 > "$work/password"
"$work/source/backfill" owner bootstrap --email owner@example.com \
  --company-name 'Synthetic Books' --password-file "$work/password"
"$work/source/backfill" owner recover --email owner@example.com --password-file "$work/password"
compose source exec -T app sh -c 'cat > /tmp/qualification.exs' < "$root/ops/qualification/seed.exs"
compose source exec -T app bin/backfill rpc 'Code.eval_file("/tmp/qualification.exs")'
wait_for_qualification_postings compose source
compose source exec -T app bin/backfill rpc 'user = Backfill.Accounts.get_user_by_email("owner@example.com"); report = Backfill.Ledger.Reports.TrialBalance.generate(user.default_tenant_id, ~D[2026-06-30]); true = report.balanced?; true = Decimal.equal?(report.totals.debits, "2400"); IO.puts("Balanced synthetic trial balance: 2400.00")'
compose source exec -T app cat /data/qualification.json > "$work/fixture.json"
url=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["attachment_url"])' "$work/fixture.json")
curl --fail --silent "http://localhost:$port$url" > "$work/download.txt"
printf 'synthetic receipt\n' > "$work/expected.txt"
cmp "$work/download.txt" "$work/expected.txt"
age-keygen -o "$work/identity" 2>/dev/null
"$work/source/recovery" backup "$work/backup.age" "$(age-keygen -y "$work/identity")"
# Restore only into a new project, with no application process enabled.
rm "$work/restore/docker-compose.prod.yml"
export COMPOSE_PROJECT_NAME="$project-restore"
"$work/restore/recovery" restore "$work/backup.age" "$work/identity"
# A new database container must find the restored cluster on the named volume.
cluster_id=$(compose restore exec -T db psql -U postgres -d backfill -Atc 'SELECT system_identifier FROM pg_control_system()')
compose restore rm --stop --force --volumes db
compose restore up -d --wait db
restored_id=$(compose restore exec -T db psql -U postgres -d backfill -Atc 'SELECT system_identifier FROM pg_control_system()')
[[ $restored_id == "$cluster_id" ]] || { echo 'Recreating the database container lost the restored cluster.' >&2; exit 1; }
compose restore exec -T db psql -U postgres -d backfill -c 'SHOW server_version'
"$work/restore/preflight.sh"
# Migration retry remains part of recovery coverage; qualify_upgrade.sh exercises
# actual distinct-release upgrades and coordinated rollback through the shipped CLI.
"$work/restore/backfill" migrate
"$work/restore/preflight.sh"
"$work/restore/backfill" start
ready=false
for _ in {1..60}; do
  if curl --fail --silent "http://localhost:$port/ready" >/dev/null; then ready=true; break; fi
  sleep 1
done
[[ $ready == true ]]
curl --fail --silent "http://localhost:$port$url" > "$work/restored-download.txt"
cmp "$work/restored-download.txt" "$work/expected.txt"

# A restored single-URL schema owner must pass preflight with every tenant table protected.
compose restore stop app
compose restore exec -T db psql -U postgres -d backfill -v ON_ERROR_STOP=1 <<'SQL'
ALTER ROLE backfill_app NOSUPERUSER NOBYPASSRLS NOCREATEDB NOCREATEROLE;
ALTER SCHEMA public OWNER TO backfill_app;
DO $$
DECLARE relation record;
BEGIN
  FOR relation IN SELECT oid::regclass AS name FROM pg_class
    WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r', 'p')
  LOOP
    EXECUTE format('ALTER TABLE %s OWNER TO backfill_app', relation.name);
  END LOOP;
END $$;
REVOKE CREATE ON SCHEMA public FROM backfill_app;
ALTER TABLE finance_accounts DISABLE ROW LEVEL SECURITY;
INSERT INTO tenants (id, name, slug, inserted_at, updated_at)
VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'Other synthetic tenant',
  'other-synthetic-tenant', now(), now());
SQL
capture_legacy_books() {
  compose restore exec -T db psql -U postgres -d backfill -At -v ON_ERROR_STOP=1 <<'SQL' > "$1"
SELECT json_agg(t ORDER BY id) FROM (SELECT * FROM finance_accounts) t;
SELECT json_agg(t ORDER BY id) FROM (SELECT * FROM finance_journal_entries) t;
SELECT json_agg(t ORDER BY id) FROM (SELECT * FROM finance_journal_entry_lines) t;
SELECT json_agg(t ORDER BY id) FROM (SELECT * FROM tenant_secrets) t;
SQL
}
capture_legacy_books "$work/legacy-before.json"
if "$work/restore/preflight.sh" > "$work/drift-preflight.log" 2>&1; then
  echo 'Preflight accepted a schema owner with disabled tenant isolation.' >&2
  exit 1
fi
grep -F 'finance_accounts' "$work/drift-preflight.log"
compose restore exec -T db psql -U postgres -d backfill -v ON_ERROR_STOP=1 \
  -c 'ALTER TABLE finance_accounts ENABLE ROW LEVEL SECURITY'

# Both ordinary Compose startup and a repeat restart must pass with the same URL.
for command in up restart; do
  if [[ $command == up ]]; then compose restore up -d app; else compose restore restart app; fi
  ready=false
  for _ in {1..60}; do
    if curl --fail --silent "http://localhost:$port/ready" >/dev/null; then ready=true; break; fi
    sleep 1
  done
  [[ $ready == true ]] || { compose restore logs app; exit 1; }
  compose restore exec -T app bin/backfill rpc 'nil = System.get_env("BACKFILL_MIGRATION_DATABASE_URL"); nil = System.get_env("BACKFILL_APP_DATABASE_PASSWORD"); :ok = Backfill.Release.Installation.verify_role!(Backfill.Repo)'
done
capture_legacy_books "$work/legacy-after.json"
cmp "$work/legacy-before.json" "$work/legacy-after.json"
tenant=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["tenant_id"])' "$work/fixture.json")
isolation=$(compose restore exec -T db psql -U backfill_app -d backfill -At -v ON_ERROR_STOP=1 -v tenant="$tenant" <<'SQL'
SELECT current_user;
SELECT count(*) FROM tenants;
SELECT count(*) FROM finance_accounts;
SELECT count(*) FROM finance_journal_entries;
SELECT count(*) FROM finance_journal_entry_lines;
SELECT set_config('app.current_tenant', :'tenant', false) IS NOT NULL;
SELECT count(*) FROM tenants;
SELECT count(*) FROM finance_journal_entries WHERE status = 'posted';
SELECT count(*) > 0 FROM finance_accounts;
SELECT count(*) > 0 FROM finance_journal_entry_lines;
SELECT set_config('app.current_tenant', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', false) IS NOT NULL;
SELECT count(*) FROM tenants;
SELECT count(*) FROM finance_accounts;
SELECT count(*) FROM finance_journal_entries;
SELECT count(*) FROM finance_journal_entry_lines;
SQL
)
[[ $isolation == $'backfill_app\n0\n0\n0\n0\nt\n1\n20\nt\nt\nt\n1\n0\n0\n0' ]]
compose restore exec -T app bin/backfill rpc 'user = Backfill.Accounts.get_user_by_email("owner@example.com"); report = Backfill.Ledger.Reports.TrialBalance.generate(user.default_tenant_id, ~D[2026-06-30]); true = report.balanced?; true = Decimal.equal?(report.totals.debits, "2400")'
"$work/restore/backfill" demo
"$work/restore/backfill" demo --email owner@example.com
compose restore exec -T app bin/backfill rpc 'user = Backfill.Accounts.get_user_by_email("owner@example.com"); {:ok, memberships} = Backfill.Accounts.list_tenant_users_for_user(user.id); true = Enum.any?(memberships, &(&1.tenant.name == "Wavelength Labs" and &1.tenant_id != user.default_tenant_id))'
echo 'PASS: fresh install, repeat init, owner setup/recovery, canonical invoices, signed file download, encrypted backup, isolated restore, migration retry, and schema-owner RLS drift detection with one database URL.'
