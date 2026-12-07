# Backfill API Guides

This package documents integration-level behavior that is not obvious from the
generated OpenAPI reference alone.

- [Authentication](./authentication.md) - bearer tokens, scopes, expiration, and revocation.
- [Pagination](./pagination.md) - list envelopes, page parameters, totals, and sorting conventions.
- [Errors](./errors.md) - standard error envelope, request IDs, common error codes, and retry guidance.
- [Invoice lifecycle](./invoices.md) - state transitions, paid marking, tombstone deletion, and retries.
- [Versioning](./versioning.md) - `/v1` compatibility policy, deprecations, and sunset headers.
- [Changelog](./changelog.md) - public API changes by date.

The generated endpoint reference is served by the app at `/docs/api`, and the
machine-readable OpenAPI 3.1 document is served at `/openapi.json`.
