# Separate native connector and release assembly

This example has two independent Mix projects. `connector/` is the provider
package; `instance/` is an operator-owned application that assembles Backfill and
selected connector dependencies into a release. Neither lives in Backfill's
`apps/` umbrella. Copy these directories to separate repositories as needed.
Backfill's application source does not need patches, generated connector copies,
or an entry in a static catalog.

The native contract is an initial implementation, limited to bank accounts and
bank transactions. This example does not qualify production image installation, asset
compilation, or whole-instance restore; see the
[native connector guide](../../docs/platform/native-connectors.md).

## Connector package

`ExampleBank` declares its settings, source identity, streams, output types and
HTTP origins. It fetches synthetic provider pages through `Context.request/2` and
returns canonical items. Transactions refer to the provider account source ID;
the host resolves that reference to the durable Backfill bank-account UUID.
Amounts remain decimal strings. The package never calls Repo, Ash resources,
workers or checkpoint persistence.

`priv/fixtures/pages.json` contains only invented data. The consuming project's
qualification script supplies those responses through the host's fixture
transport; the `.invalid` endpoint is deliberately not a real banking service.

To compile the example in this checkout, run `mix deps.get` and
`mix compile --warnings-as-errors` in `connectors/example/connector`. It uses
the SDK source in `packages/connector-sdk`. If you copy the connector into its
own repository, set `BACKFILL_PATH` to your pinned Backfill checkout first.

## Assemble without a core fork

Use a pinned checkout of Backfill and a separately checked-out connector package.
The instance depends on Backfill core, Backfill web, the connector SDK and the
selected provider package. Its overrides resolve the SDK and core from the
same pinned foundation checkout across the dependency tree.

From a copy of `instance/`, with the toolchain specified by Backfill:

```sh
export BACKFILL_PATH=/absolute/path/to/pinned-backfill
export BACKFILL_REVISION="$(git -C "$BACKFILL_PATH" rev-parse HEAD)"
export BACKFILL_CONNECTOR_PATH=/absolute/path/to/example-bank
cp "$BACKFILL_PATH/mix.lock" mix.lock
mix deps.get
MIX_ENV=prod mix compile --warnings-as-errors
MIX_ENV=prod mix release backfill
```

Commit the instance's dependency lockfile and package selections in its own
repository. The path dependencies are the example's assembly mechanism; their
checkouts must be pinned by the deployment repository or build pipeline. Replace
the connector path dependency with a pinned Git or Hex dependency for distribution,
and record the matching reviewed artifact digest and revision in configuration.
A production release also needs Backfill's built static assets and the normal
runtime environment; release-image qualification remains a separate plan item.

`config/config.exs` imports Backfill's configuration and explicitly registers
`ExampleBank`. Merely adding a dependency does not select executable code. For
this local source example, the package digest covers `mix.exs`, `lib/`, and `priv/`
with deterministic ordering. Its source label plus digest identifies the sample;
production builds should use immutable package artifacts and pinned revisions.
The configuration records the selected foundation revision as host identity.
Pending jobs from a different implementation identity must be resolved explicitly.

Mix copies the foundation runtime configuration into the release using
`runtime_config_path`. The resulting binary does not require the source checkout
or the build-time `BACKFILL_PATH`/`BACKFILL_CONNECTOR_PATH` variables. Existing
foundation release overlays are included in the instance release.

## Qualification and upgrade check

From Backfill's toolchain environment:

```sh
./connectors/example/check.sh /path/to/committed-backfill
./connectors/example/check.sh /path/to/revision-a /path/to/revision-b
```

The script copies both projects outside the foundation, builds the real dependency,
creates a dedicated `backfill_connector_*` database, and imports the first fixture
page. It then rebuilds against the selected foundation, resumes with an overlapping
provider page, and repeats the empty final page. Checks cover stable connection
configuration, account/transaction UUIDs, dependency resolution, duplicate replay,
checkpoint persistence, exact decimal amounts, the expected package digest for each stage, and rejection of an incompatible
host version. Finally it assembles a release and checks registration from its
binary. The database and evidence directory remain available for inspection; no
existing development database is selected or dropped. The guarded fixture script
starts its dedicated Repo with a normal connection pool so results remain durable
across independent host processes; it does not use a rolled-back test sandbox.

An optional `BACKFILL_DEPS_CACHE` can point at a prepared dependency source cache.
Credentials for the local qualification database use Backfill's usual test
configuration. The migration role must support the existing migration chain.

One path proves a same-revision rebuild. Two paths require distinct committed
foundation revisions and exercise the same persisted data without changing the
connector. Run both paths for each supported foundation upgrade; a passing pair
does not establish compatibility with every revision or a future contract.

This check proves fixture ingestion and release composition. Production image
installation, static assets, whole-instance restore, and live provider acceptance
remain separate checks. Keep revision-specific results in the relevant PR or
release notes rather than treating this example as a permanent qualification log.

### Continuing a stream across the SDK extraction

Pause import scheduling and let running pages finish before taking the backup.
Record the stream, connection, last committed checkpoint and pending job IDs.
After upgrading, verify the connector package and its settings. Cancel the old
pending job and enqueue a manual import for the same connection and stream.
The new job pins the installed implementation and resumes the committed
partition checkpoint. Leave the cursor intact. After confirming the imported
amounts and source IDs, re-enable scheduling.

The two-checkout rehearsal leaves a pending job on the original host, verifies
its old pin fails admission on the new host, and exercises this replacement
procedure with overlapping pages. The replay checks existing account and
transaction UUIDs, totals, configuration and the final cursor.
