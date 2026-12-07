defmodule BackfillMercury.MixProject do
  use Mix.Project

  @source_url "https://github.com/backfill-io/backfill"

  def project do
    [
      app: :backfill_mercury,
      version: "0.1.0",
      elixir: "~> 1.19",
      description: "Mercury IO credit-card imports for Backfill",
      source_url: @source_url,
      package: [
        licenses: ["AGPL-3.0-only"],
        links: %{"Source" => @source_url <> "/tree/main/connectors/mercury"},
        files: ["lib", "mix.exs", "README.md", "LICENSE", "NOTICE"]
      ],
      deps: [sdk_dependency(), {:decimal, "~> 3.1"}]
    ]
  end

  def cli, do: [preferred_envs: ["hex.build": :package, "hex.publish": :package]]

  defp sdk_dependency do
    path = Path.expand("../../packages/connector-sdk", __DIR__)

    if Mix.env() != :package and File.exists?(Path.join(path, "mix.exs")),
      do: {:backfill_connector_sdk, path: path},
      else: {:backfill_connector_sdk, "~> 0.1"}
  end

  def application, do: [extra_applications: [:logger]]
end
