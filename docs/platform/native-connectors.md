# Native connector packages

Backfill runs reviewed Elixir connector dependencies through
`Backfill.Connectors.Contract` version 1.

Connectors appear in the catalog only after explicit registration with
`Backfill.Connectors.Registry`. The host renders settings, credential,
connection-test and account-selection controls in authenticated admin pages.
`Backfill.Connectors.Connections` manages canonical connections and encrypted secrets;
`Backfill.Connectors.Imports` owns manual imports;
`Backfill.Connectors.Schedules` owns poll schedules.
Every web mutation passes the current actor. Disconnecting archives the connection
and revokes its credentials while preserving its ID and import history.

Each scheduled occurrence is a distinct durable import job. Completion keeps its
progress and page evidence and creates the next occurrence. Changes to settings,
credentials or package identity fence work accepted under the earlier identity.
Pages commit records, source evidence, progress and cursor together. A failed page
cannot advance the cursor. Retries honor provider backoff and connection concurrency.

The supported item types are `bank_account` and `bank_transaction`. The host
resolves transaction dependencies to canonical account UUIDs and preserves replay
identity and authenticated accounting authority. GL-document imports, connector
OAuth, reverse sync, uploaded code, custom records/fields, accounting hooks,
UI contributions, and arbitrary executable routes/jobs are outside this contract.
Native invoice payment links, extraction, and posting policies remain application
features; they do not use an extension runtime.

## Develop a separate integration

Start with the [external connector and consuming instance example](../../connectors/example/README.md).
Depend on the standalone `backfill_connector_sdk` package in `packages/connector-sdk`.
Implement the public callbacks using types directly under `Backfill.Connectors`:
`Context`, `Descriptor`, `Stream`, `PreparedStream`, `Page`, `Item` and `Error`.
`Backfill.Connectors.HTTP` implements the HTTP capability supplied in the context. Declare settings, secret names, HTTP origins, streams, currency capabilities
and supported host versions. Use the supplied HTTP context and return canonical
items; the host owns persistence and cursor advancement.

Add the package as a pinned Mix dependency in the consuming release and explicitly
register its module, package SHA-256 and source revision. Include an immutable
foundation release identity. Native dependencies are trusted application code;
registration does not create an isolation sandbox.

Exercise the connector with provider fixtures and a consuming instance backed by
a dedicated test database. Verify host ingestion, duplicate replay, checkpoint
recovery and accounting results. To qualify compatibility across releases, run
the connector against each supported foundation version. See the
[release qualification matrix](../operations/qualification.md).
