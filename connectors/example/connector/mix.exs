defmodule ExampleBank.MixProject do
  use Mix.Project

  def project do
    foundation = System.get_env("BACKFILL_PATH") || Path.expand("../../..", __DIR__)

    [
      app: :example_bank,
      version: "0.1.0",
      elixir: "~> 1.19",
      deps: [{:backfill_connector_sdk, path: Path.expand("packages/connector-sdk", foundation)}]
    ]
  end

  def application, do: [extra_applications: [:logger]]
end
