# Monitoring a self-hosted instance

Use the [operations guide](../../ops/README.md) for installation, startup,
upgrades, and recovery. Keep the database, files, and persistent encryption keys
together; never generate a replacement key to troubleshoot an existing instance.

## Health and jobs

`GET /health` checks HTTP liveness. `GET /ready` checks database access and Oban
configuration, returning 503 if either check fails. Readiness does not prove
provider availability, successful job execution, or correct financial results.

A signed-in Backfill admin can inspect jobs at `/admin/oban` and runtime metrics
at `/admin/dashboard`. These routes require both authentication and the Backfill
admin privilege. Metrics database functions are installed by maintenance
migrations; the restricted application role does not create schema objects.

Inspect application and PostgreSQL container logs when startup fails. Use the
configured Compose project and private environment file described in the
operations guide. For development, `mix phx.server` prints local logs. Do not
attach raw logs containing financial records or credentials to public issues.

## Optional error reporting

Error reporting is off by default. A nonblank `SENTRY_DSN` explicitly enables
Sentry error reporting and tracing for that installation; `SENTRY_RELEASE` can
identify its revision. Blank and unset DSNs install no Sentry logger or telemetry
handlers and disable span export. Log streaming and source-code uploads stay off.
Sentry is an optional bundled integration, with no account or DSN required to run
Backfill. Test runs always disable external reporting.

Production writes provider-neutral JSON logs to standard output, suitable for
container logs or an operator's own log collector. Local health, job inspection,
and accounting checks work without an external monitoring service.

Capability-bearing recovery/payment routes suppress application request logs.
Configure your reverse proxy and access-log collector to omit those raw URLs too;
application filtering does not control proxy logs. Sentry omits request bodies,
cookies and query strings, normalizes request paths to route templates, and
restricts root/child trace attributes. Application error messages and stacktraces
remain available and can still contain private operational data. Set collector
access and retention accordingly; see [data retention](data_retention.md).

Use synthetic data when validating telemetry or sharing a reproduction. A
healthy dashboard does not replace checking balanced reports and completing a
backup and restore rehearsal.
