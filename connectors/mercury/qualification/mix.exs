defmodule BackfillMercuryQualification.MixProject do
  use Mix.Project

  def project do
    foundation = System.fetch_env!("BACKFILL_PATH") |> Path.expand()
    connector = System.fetch_env!("BACKFILL_CONNECTOR_PATH") |> Path.expand()

    [
      app: :backfill_mercury_qualification,
      version: "0.1.0",
      elixir: "~> 1.19",
      test_paths: [Path.join(connector, "test"), "test"],
      deps: [
        {:backfill_connector_sdk,
         path: Path.join(foundation, "packages/connector-sdk"), override: true},
        {:backfill_core,
         path: Path.join(foundation, "apps/backfill_core"), override: true, env: :test},
        {:backfill_mercury, path: connector}
      ]
    ]
  end

  def application, do: [extra_applications: [:logger]]
end
