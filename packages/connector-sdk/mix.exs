# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: Apache-2.0

defmodule BackfillConnectorSDK.MixProject do
  use Mix.Project

  @source_url "https://github.com/backfill-io/backfill"

  def project do
    [
      app: :backfill_connector_sdk,
      version: "0.1.0",
      elixir: "~> 1.19",
      description: "Contract and data types for native Backfill connectors",
      source_url: @source_url,
      package: [
        licenses: ["Apache-2.0"],
        links: %{"Source" => @source_url <> "/tree/main/packages/connector-sdk"},
        files: ["lib", "mix.exs", "LICENSE", "NOTICE"]
      ],
      deps: []
    ]
  end
end
