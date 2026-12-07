# Integration interfaces

External applications can read and write through the authenticated REST API.
The running instance serves its OpenAPI contract at `/openapi.json`. Financial
document writes use the same posting workflows as the application. See the
[REST API guide](api/README.md).

Bank connector packages implement `Backfill.Connectors.Contract` from
`backfill_connector_sdk`. The host supplies credentials and HTTP capabilities,
commits normalized records and advances checkpoints. See the
[connector contract](platform/native-connectors.md) and the
[external package and consuming instance](../connectors/example/README.md).

Core Ash domains, policy modules and worker queue names are internal to the
installed release. Use the [architecture guide](ARCHITECTURE.md) to locate
their implementations.
