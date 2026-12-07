# Native Mercury connector

`BackfillMercury.Connector` imports Mercury IO credit accounts and card transactions
through Backfill's native connector contract. It is a separate Mix package outside
the umbrella, with application name `:backfill_mercury`, version `0.1.0`, contract
major `1`, and a `~> 0.1` Backfill host requirement.

## Set up Mercury

As a company admin, open **Connectors**, choose **Mercury** and enter a Mercury
API token. The connector polls Mercury over outbound HTTPS. Test the connection,
select credit accounts and any card or date filters, then save. Checking and
savings accounts use Financial Connections.

The `bank_transactions` stream imports the required credit accounts before their
card transactions. The standalone `credit_accounts` stream is disabled by default.
Review the stream schedules or choose **Import** to run a stream immediately.
Open **Import history** to see its result.

Each connection has its own credential reference, schedules and checkpoints.
Disconnecting preserves its import history. A new connection has its own import
history and leaves previously imported accounts and transactions with the original
connection.

## Publishing the SDK and connector

The SDK and Mercury use independent Hex releases. From the Backfill repository
root, run `(cd packages/connector-sdk && mix hex.build)` and
`(cd connectors/mercury && mix hex.build)` to inspect each package's files,
license and dependencies. The Mercury archive requires `backfill_connector_sdk`
from Hex. Development and tests in this checkout use the local SDK.
If your shell already sets `MIX_ENV`, use `MIX_ENV=package` for the Hex tasks.

For the first public releases, authenticate with `mix hex.user auth`, then run
`mix hex.publish package` in `packages/connector-sdk` first and
`connectors/mercury` second. Select the Backfill organization as owner when
prompted. See the [Hex publishing guide](https://hex.pm/docs/publish).

## Compose and register the package

Use a separate consuming Mix project, as in
[`qualification/mix.exs`](qualification/mix.exs). For a local assembly, the
dependency selection is:

```elixir
deps: [
  {:backfill_connector_sdk, path: "/path/to/backfill/packages/connector-sdk", override: true},
  {:backfill_core, path: "/path/to/backfill/apps/backfill_core", override: true},
  {:backfill_mercury, path: "/path/to/backfill/connectors/mercury"}
]
```

Pin the source checkout used by the assembly. The qualification project selects
the core dependency's `:test` environment so it can reuse host database fixtures;
that test project is not a production deployment template. The
[separate instance example](../example/README.md) documents
the wider web/release composition boundary.

Installing a dependency does not register it. Explicit registration uses:

```elixir
config :backfill_core, Backfill.Connectors.Registry, [
  {BackfillMercury.Connector,
   package_digest: package_digest,
   source_revision: mercury_revision}
]

config :backfill_core, :connector_host_release, backfill_revision
```

`package_digest` must be the lowercase SHA-256 digest of the selected package;
`mercury_revision` and `backfill_revision` identify the immutable sources or release
artifacts being assembled. The complete executable
[`qualification/config/config.exs`](qualification/config/config.exs) derives the
digest from sorted package paths and contents and registers the compiled module.
The host also records the actual BEAM/descriptor identity. A package version alone
does not pin an import job.

The consuming instance must provide an ordinary Mercury `TenantConnection`, its
encrypted `api_token` secret reference, and validated `config["settings"]`:

| Setting | Meaning |
|---|---|
| `account_ids` | Comma/whitespace-separated Mercury credit-account IDs; blank selects all discovered credit accounts |
| `card_ids` | Comma/whitespace-separated card IDs; blank selects all cards |
| `import_start_date` | Optional ISO date sent as the provider's `postedStart` filter |

Credentials are declared separately from settings. The host injects the token into
HTTP requests to `https://api.mercury.com`; callbacks never receive the token.
Connection tests and `account_ids` option discovery use the existing `Imports`
APIs. For an isolated connection already prepared for native execution, a caller
with connector-write permission can enqueue a manual import:

```elixir
Backfill.Connectors.Imports.enqueue(
  tenant_id,
  connection.id,
  "bank_transactions",
  actor: actor
)
```

The connection argument is its canonical database UUID, not its provider-facing
connection label. `credit_accounts` is a separate stream, disabled by default;
`bank_transactions` imports its account dependencies first. The host reconciles declared schedules with saved per-stream controls. Each successful scheduled run creates a new occurrence and keeps its own evidence.

## Data and checkpoint behavior

- The provider key is `mercury`. Provider account and transaction
  IDs become stable source identities; the host resolves account references to
  durable Backfill UUIDs and owns persistence and bookkeeping fields.
- Preparation discovers credit-account, card and statement-period aliases. The
  transaction partition retains sorted `accountIds`, sorted `cardIds`, and nullable
  `postedStart`. Account refreshes use the original unpartitioned stream.
- Native checkpoints are `%{"cursorValue" => opaque_token}`. Explicit provider
  next-page tokens take precedence, full pages can use the final source ID, and
  empty terminal pages retain the entire previous checkpoint. Stalled pagination
  fails. Checkpoints belong to the connection that created them.
- Each page places account records before transactions and keeps the combined
  count within the host's 1,000-record budget. The provider transaction limit is
  `1000 - selected_account_count`. A failed page commits neither its records nor
  its checkpoint; prior successful pages remain resumable.
- Fractional JSON numbers arrive from the host as exact decimal strings; integers
  remain integers. Monetary normalization rejects floats and non-finite values,
  preserves large values and sub-cent precision, and never rounds to two decimals.
- Skips retain named reasons and `%{"sourceId" => id, "documentType" =>
  "bank_transaction"}` evidence. The host stores this under `sourceEvidence` with
  the advancing checkpoint; it accepts at most 16 KiB of JSON evidence. Cancelled,
  failed, blocked, undated, unselected-card and unmapped/non-credit records remain
  inspectable without storing raw provider responses.
- Unselected or ambiguous account aliases are skipped to prevent assigning a
  transaction to the wrong account.
- Balance observations update only current/available balances and their observation
  timestamp. They preserve the account's `updated_at` authority timestamp so later
  unposting or reconciliation changes remain valid. Identity changes and posted
  financial corrections still require the host's supported accounting workflows;
  provider metadata cannot overwrite bookkeeping authority.

## Run qualification

From the Backfill repository root, with its pinned Elixir/OTP toolchain, normal test
database environment and `CREDENTIALS_KEY` configured:

```sh
mise exec -- bash connectors/mercury/qualification/check.sh
```

The script creates a consuming project outside the checkout, compiles the actual
Mercury dependency, creates and migrates a dedicated `backfill_mercury_*` database,
and runs the package and persisted host-import tests with warnings treated as
errors. Tests inject provider fixtures; they do not call a live Mercury account.
The database and assembly are retained for inspection. `evidence.txt` and
`qualification.log` record the result in the printed assembly directory.

`BACKFILL_DEPS_CACHE` may select existing dependency sources. Set
`BACKFILL_MERCURY_QUALIFICATION_DIR` to reuse an assembly outside the checkout;
its dedicated database name is retained. `BACKFILL_PATH` can select the foundation
checkout. Additional arguments are forwarded to `mix test`.

The qualification covers real ingestion, pagination/resume, exact source amounts,
duplicate replay, failure rollback and accounting preservation. It does not prove
a two-release foundation upgrade, live provider behavior, or production
image/restore readiness. The [release qualification checklist](../../docs/operations/qualification.md)
describes the checks for those release and operator workflows.
