# Release qualification

Each row needs the tested revision/image, environment, result, and evidence location. Private financial evidence remains private. Do not mark a row passed solely because code inspection suggests it should work.

| Area | Scenario | Pass condition |
|---|---|---|
| Clean install | Empty database, local volumes, no vendor keys | Owner/company setup and manual bookkeeping work with no default credentials |
| Local auth | Login, logout, invalid password, expiry, reset, local recovery without mail, second setup attempt | Correct access; revoked sessions fail; no duplicate owner setup or mandatory email provider |
| Authorization | Member versus owner, another company, API/browser/upload/download | Access checks and actor attribution remain correct; FORCE RLS with non-superuser role |
| Banking | Configure provider, link, refresh, retry, duplicate event, relink/disconnect | No subscription gates, duplicate transactions, lost source identity, or unexplained reconciliation change |
| Mercury imports | Create an Elixir Mercury connection; partial-page failure/resume, replay and IO account filters | Stable source/account IDs and cursor partitions; no duplicate records or changed downstream journals/reconciliation |
| Product surface | Primary bookkeeping loop plus secondary existing documents and REST consumers | Documents remain reachable, and REST consumers can complete the supported workflow |
| Extraction | PDF/image, more than ten prior scans, review/commit, repeated job | One review/commit result, preserved original/evidence, normal posting workflow |
| Provider failure | Missing/invalid key, timeout, throttling, malformed extraction | Actionable status, bounded retries; manual workflow remains available |
| Accounting | Uncoded account, invoice/expense/payment, reversal, locked period, relevant currencies | Balanced expected journals, correct UUID/precision handling, locks and history intact |
| URLs | Localhost HTTP and chosen custom HTTPS host | Login, LiveView, bank linking, API, uploads/downloads use the configured origin |
| Persistence | Restart and image replacement with volumes preserved | Books, files, settings, and decryptable credentials remain available |
| Upgrade | Restore baseline then upgrade through documented process | Baseline reports match at the same cutoff; intended migrations complete |
| Recovery | Restore pre-upgrade backup into isolated instance | Database/files/keys are coherent; external jobs remain disabled until explicitly re-enabled |
| Native import runtime | Clean image, pinned native packages, timeout/failure recovery and tenant isolation | Native dispatch preserves durable progress and accounting; reviewed packages use host services; no claim of untrusted-code sandboxing |
| Contributor setup | Follow public instructions for a separate Elixir connector package and consuming release | Dependencies, assets, migrations, demo, conformance and host-ingestion tests work without private access or core source edits |
| Connector compatibility | Upgrade the foundation under the external example; try an incompatible contract | Compatible upgrade requires no connector/core source edits and preserves IDs/checkpoints; incompatible registration fails before imports start |
| Footprint | Named reference environment and representative workload | Measured resource requirements documented; only tested platforms claimed |

Provider-backed checks should use supported test environments where available. If a feature requires a controlled real-account test, the operator must authorize that connection and its costs; avoid copying its contents into public evidence. Record limitations honestly rather than implying fixture coverage proves live provider access.

To qualify an upgrade from the installation holding your books, complete a
month-end close on the approved books with reports tied to the same cutoff. Record the source revision, image digest and checksum
of the operations archive. Repeat the affected checks, upgrade, restore and
close tie-out whenever a fix changes the candidate.

## Manually qualify the installation holding your books

For a release that supports only fresh installations, the workflow rehearses
installation and restore with synthetic books. Follow this procedure to qualify
an upgrade of existing books.

1. **Identify the running application container.** List the running containers and
   pick the Phoenix app serving your books. Substitute its name below. These
   commands read image metadata and one packaged file. Keep the results in a
   private qualification record.

   ```sh
   docker ps --format '{{.Names}}  {{.Image}}'
   app=YOUR_RUNNING_APP_CONTAINER
   image_id=$(docker inspect --format '{{.Image}}' "$app")
   docker image inspect --format '{{json .RepoDigests}}' "$image_id"
   docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$image_id"
   docker exec "$app" cat /app/release.sha256
   ```

   Select the registry digest for the deployed repository. If the revision
   label or packaged digest is missing, use the deployment build record for
   that exact image and record the missing field. Keep an unidentified origin
   pending. A checkout SHA or mutable tag alone cannot identify the running bytes.

2. **Pick a closed month and save the reference reports.** Record the company,
   cutoff, fiscal period, currency, basis and report filters. Export the trial
   balance by account UUID, balance sheet, profit and loss, open receivables and
   payables, and reconciliation balances for the accounts you use. Record
   document counts and a posted and reversed journal where available. Keep the
   reports private. Use a coordinated backup that includes the close and its
   matching files and keys. Record the encrypted archive checksum and the
   checksum of the exact operations bundle separately.

3. **Restore only on the rehearsal host.** Use a separate installation with
   unused volumes and no route to production databases, storage, or external
   providers. Preload the two images and operations bundles, and block outbound
   traffic from the application containers before starting either version.
   A copied database can contain active jobs and provider credentials.
   For a managed installation follow [Backup and restore](../../ops/README.md#backup-and-restore)
   in a fresh private directory with an unused Compose project. Restore leaves
   the app stopped.

4. **Compare the same reports three times on that host.** Start the isolated
   baseline and compare its reports to the saved close. Upgrade the clone with
   the exact candidate image and reviewed operations bundle. With the candidate
   maintenance tools, pass `--cutoff YYYY-MM-DD` to both the dry run and
   upgrade, using the agreed month end. Export the reports again. Roll back the
   clone using the candidate maintenance tools and repeat the exports from
   the restored baseline. Confirm the checkpoint and host before accepting
   rollback. Start only the isolated app to export the business reports.

   Record the revision, image, cutoff and private report location for each
   stage. Match per-account debits and credits, report totals, reconciliation
   state and journal links. An unexplained difference keeps the upgrade open.
   The managed check compares ledger balances, identity fingerprints and
   credential decryption. The report exports also exercise the reporting code
   and each report's filters.

5. **Record the scope of provider acceptance separately.** For personal books,
   record which integrations you actually use and their last successful
   operation. A live banking or extraction release check requires a separate,
   authorized run. Mark untested integrations pending in the release matrix.

## Database pool sizing

To compare pool sizes on a reference host, migrate a disposable
`backfill_pool_*` database with test configuration. Export `DB_NAME`,
`DB_HOST`, `DB_PORT`, `DB_USER=backfill_app` and its `DB_PASSWORD` for
the run. Run the script from `apps/backfill_core` with the candidate pool size.

```sh
MIX_ENV=test mix run --no-start ../../scripts/qualification/connector_pool.exs 10
```

The fixture reads the release queue limits. It runs three imports, five
policy workers and four interactive invoice readers. It fills the other
47 job slots with audit writes to measure database pressure at the configured
concurrency. Each run reports checkout and search latency, connection errors,
serialization conflicts and committed record counts. Run each pool size
against a fresh clone of the same migrated database.

On the macOS reference host (48 GiB RAM, PostgreSQL 16.9, two BEAM schedulers),
two runs with the default pool of ten had checkout p95 of 8.4–8.9 ms and
invoice search p95 of 9.2–9.3 ms. With 20 connections the respective figures
were 4.8–5.3 ms and 6.6–6.7 ms. Each run posted all 30 expected journals and
completed without connection errors.
