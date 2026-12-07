# Third-party notices

The Backfill application and REST API client use AGPL-3.0-only. The connector
SDK uses [Apache-2.0](../packages/connector-sdk/LICENSE). Its license and notice
ship in the SDK package and under `/app/licenses/elixir/backfill_connector_sdk`
in the host release. Third-party software retains its original license. Do not replace third-party copyright notices with Backfill's copyright.

| Bundled asset | Source | License text |
| --- | --- | --- |
| TASA Explorer font | [Google Fonts / TASA Typeface Collection](https://github.com/google/fonts/tree/main/ofl/tasaexplorer) | [SIL OFL 1.1](tasa-explorer-OFL.txt) |
| IBM Plex Mono fonts in the PDF reports | [IBM Plex / Google Fonts](https://github.com/google/fonts/tree/main/ofl/ibmplexmono) | [SIL OFL 1.1](ibm-plex-mono-OFL.txt) |
| Heroicons 2.2.0 | [Tailwind Labs](https://github.com/tailwindlabs/heroicons/tree/v2.2.0) | [MIT](heroicons-MIT.txt) |
| daisyUI 5.0.35 | [daisyUI](https://github.com/saadeghi/daisyui/tree/v5.0.35) | [MIT](daisyui-MIT.txt) |
| topbar 3.0.0 | [Buu Nguyen](https://github.com/buunguyen/topbar) | [MIT](topbar-MIT.txt) |

The bundled font subsets retain the original copyright in the OFL notice. The vendored JavaScript also retains its upstream notices. Backfill's
logo and application code are covered by the root license unless noted otherwise.

Elixir and JavaScript dependencies are versioned in `mix.lock` and
`pnpm-lock.yaml`. Their package license and notice files are authoritative.
Release builds copy the available dependency license files into `/app/licenses`
alongside these notices and the root license. Native binaries and the base image
also carry their upstream terms; Debian package notices live under
`/usr/share/doc`. Publication review must cover the actual assembled artifact,
including any separately selected connector packages.
