defmodule BackfillInstance.MixProject do
  use Mix.Project

  def project do
    foundation = System.fetch_env!("BACKFILL_PATH") |> Path.expand()
    connector = System.fetch_env!("BACKFILL_CONNECTOR_PATH") |> Path.expand()

    [
      app: :backfill_instance,
      version: "0.1.0",
      elixir: "~> 1.19",
      deps: [
        {:backfill_connector_sdk,
         path: Path.join(foundation, "packages/connector-sdk"), override: true},
        {:backfill_core,
         path: Path.join(foundation, "apps/backfill_core"), override: true, env: Mix.env()},
        {:backfill_app, path: Path.join(foundation, "apps/backfill_app"), env: Mix.env()},
        {:example_bank, path: connector}
      ],
      releases: [
        backfill: [
          applications: [
            backfill_core: :permanent,
            backfill_app: :permanent,
            example_bank: :permanent
          ],
          runtime_config_path: Path.join(foundation, "config/runtime.exs"),
          overlays: [Path.join(foundation, "rel/overlays")]
        ]
      ]
    ]
  end

  def application, do: [extra_applications: [:logger]]
end
