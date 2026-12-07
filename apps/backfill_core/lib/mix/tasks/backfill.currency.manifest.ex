# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Currency.Manifest do
  @shortdoc "Generates the server currency exponent manifest"
  @moduledoc """
  Generates the ISO currency exponent manifest consumed by native connector contract
  tests. Pass `--check` to fail when the checked-in manifest is stale.
  """

  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Money.Currency

  @impl Mix.Task
  def run(args) do
    {:ok, _started} = Application.ensure_all_started(:localize)

    entries = Enum.map(Currency.codes(), &{&1, Currency.exponent!(&1)})

    manifest =
      [
        "{\n",
        Enum.map_join(entries, ",\n", fn {code, exponent} ->
          "  #{Jason.encode!(code)}: #{exponent}"
        end),
        "\n}\n"
      ]
      |> IO.iodata_to_binary()

    path = Path.expand("../../../priv/currency_manifest.json", __DIR__)

    if "--check" in args do
      if File.read(path) != {:ok, manifest},
        do: Mix.raise("currency manifest is stale; regenerate it")

      Mix.shell().info("Currency manifest is current")
    else
      File.write!(path, manifest)
      Mix.shell().info("Generated #{path}")
    end
  end
end
