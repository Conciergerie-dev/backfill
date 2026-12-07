# Backfill core

`backfill_core` owns the accounting domain, Ash resources, PostgreSQL repository,
canonical ingestion workflows, policies, background jobs, storage, and credential
encryption. Phoenix and connector packages use these domain boundaries.

Use the root [development guide](../../CONTRIBUTING.md) for setup. Run focused
core tests from this directory:

```sh
mix test test/backfill/release/installation_test.exs
```

- [`lib/backfill/`](lib/backfill/) contains domain code and services.
- [`priv/repo/migrations/`](priv/repo/migrations/) contains the ordered database migrations.
- [`test/fixtures/`](test/fixtures/) contains synthetic test data, including bookkeeping
  scenarios and source-schema fixtures for upgrade checks.
- [`../../connectors/`](../../connectors/) contains native connector packages and
  an example of extending a separately assembled Backfill instance.

Credential encryption requires the instance's persistent `CREDENTIALS_KEY`.
`Backfill.Vault` is the internal Cloak encryption service; users do not select an
encryption mode. Preserve the key with database and file backups.

Read the [accounting and authorization rules](../../CONTRIBUTING.md#accounting-and-authorization-rules) before changing authorization, tenant
isolation, or GL-posting workflows. Production commands are documented in the
[operations guide](../../ops/README.md).
