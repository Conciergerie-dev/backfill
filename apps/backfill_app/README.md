# Backfill web application

`backfill_app` contains the Phoenix endpoint, LiveViews, REST API, authentication
plugs, and browser assets. It runs alongside `backfill_core` in the root umbrella
and shares its database and domain services.

Start with the root [development guide](../../CONTRIBUTING.md). From the repository
root, run `mix phx.server` to start both applications. Run web tests from this directory:

```sh
mix test test/backfill_web/live/login_live_test.exs
```

Use `pnpm` for JavaScript tooling in `assets/`. The UI uses Tailwind and the vendored
daisyUI component/theme plugins: buttons, forms, alerts, and light/dark color tokens
rely on them. The retained asset licenses are in [`licenses/`](../../licenses/).

Web mutations pass the authenticated actor to core workflows. GL-posting documents
must use their workflow/reactor pipeline; see [accounting and authorization rules](../../CONTRIBUTING.md#accounting-and-authorization-rules).
For production installation, use the [operations guide](../../ops/README.md).
