# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Migration.Rehearse do
  @moduledoc "Runs fresh-install and merge-base upgrade migration verification."
  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Testing.MigrationRehearsal

  @shortdoc "Rehearses database migrations against legacy data"

  @impl Mix.Task
  def run(args) do
    {opts, _positional} =
      OptionParser.parse!(args,
        strict: [
          base: :string,
          evidence: :string,
          json: :boolean,
          keep_databases: :boolean
        ]
      )

    rehearsal_opts =
      [
        base: opts[:base],
        evidence_dir: opts[:evidence],
        keep_databases: opts[:keep_databases]
      ]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    case MigrationRehearsal.run(rehearsal_opts) do
      {:ok, result} -> render(result, opts[:json])
      {:error, result} -> Mix.raise(render(result, opts[:json]))
    end
  end

  defp render(result, true) do
    output = Jason.encode!(result, pretty: true)
    Mix.shell().info(output)
    output
  end

  defp render(result, _json?) do
    message =
      "Migration rehearsal #{result["status"]}: #{length(result["changed_migrations"] || [])} changed migrations"

    Mix.shell().info(message)
    message
  end
end
