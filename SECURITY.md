# Security reporting

Backfill handles financial records and provider credentials. Do not report
vulnerabilities with exploit details, real books, passwords, API keys, database
dumps, or backup files in public issues or pull requests.

Use the **Report a vulnerability** button in the repository’s Security tab, or
email [security@backfill.io](mailto:security@backfill.io) to reach the team privately.

Include the affected revision, deployment type, impact, and minimal synthetic
reproduction. Redact identifiers and secrets. A fix is not complete until the
affected behavior and tenant boundary have regression coverage.

Backfill is in beta. There is no supported historical release series or
guaranteed response time. Operators manage their provider credentials, access
controls, updates, and encrypted backups. See
[the operations guide](ops/README.md). Connector packages execute as trusted
application code and must be reviewed before installation.

Most Ash domains use `:when_requested` authorization. Ledger and search entry
points require a tenant-matched actor with finance read access. Other callers
must supply the actor when invoking a domain on behalf of a user. Trusted
application code and installed connector packages share the application's
privileges. Restrict installation and application database credentials to the
instance operator.

## Dependency advisory exceptions

The Hex audit keeps two exceptions visible in its output. Reassess both when
updating Cloak dependencies, changing the vault cipher list or adding encrypted
field types.

- EEF-CVE-2026-95105 affects the AES-CTR cipher in Cloak. Backfill's vault
  enforces authenticated AES-GCM for encryption and decryption, including
  fallback keys.
- EEF-CVE-2026-94206 affects the optional PBKDF2 field in Cloak Ecto. Backfill
  uses encrypted binary fields and bcrypt password hashing. The PBKDF2
  dependency and field implementation are absent from the supported build.

The [advisory regression tests](apps/backfill_core/test/backfill/vault/advisory_safety_test.exs)
exercise the vault configuration, ciphertext authentication, and the absence
of PBKDF2 modules and application references. Remove an exception when a
dependency update resolves it.
