# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.LedgerCi.Corpus do
  @moduledoc "Runs a deterministic LedgerCI corpus and verifies semantic replay stability."
  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Testing.{Company, LedgerCICorpus}
  alias Ecto.Adapters.SQL.Sandbox

  @shortdoc "Verify a small, medium, or large LedgerCI corpus"

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    sandbox_owner =
      if Application.get_env(:backfill_core, :environment) == :test do
        Sandbox.mode(Backfill.Repo, :manual)
        Sandbox.start_owner!(Backfill.Repo, shared: true)
      end

    try do
      {opts, positional} =
        OptionParser.parse!(args,
          strict: [size: :string, evidence: :string, json: :boolean, keep: :boolean]
        )

      size = opts[:size] || List.first(positional) || "small"

      runner_opts =
        [evidence_dir: opts[:evidence]]
        |> Enum.reject(fn {_key, value} -> is_nil(value) end)

      case LedgerCICorpus.verify(size, runner_opts) do
        {:ok, result} ->
          with_cleanup(result, opts[:keep], fn -> render_success(result, opts[:json]) end)

        {:error, reason, result} ->
          with_cleanup(result, opts[:keep], fn ->
            Mix.raise("LedgerCI corpus verification failed: #{inspect(reason)}")
          end)
      end
    after
      if sandbox_owner do
        Sandbox.stop_owner(sandbox_owner)
      end
    end
  end

  defp render_success(result, json?) do
    replay = result.ledger_ci

    output = %{
      status: "passed",
      scenario_id: result.context.scenario.id,
      scenario_hash: result.context.scenario.hash,
      tenant_id: result.context.tenant.id,
      semantic_hash: replay.after_hash,
      entry_count: replay.after_entry_count,
      version_count: replay.version_count,
      evidence: result.paths
    }

    Mix.shell().info(
      if(json?,
        do: Jason.encode!(output, pretty: true),
        else:
          "LedgerCI corpus #{output.scenario_id} passed with semantic hash #{output.semantic_hash}"
      )
    )
  end

  defp with_cleanup(result, keep?, function) do
    function.()
  after
    if result.context.tenant && !keep? do
      case Company.destroy(result.context.tenant.id) do
        :ok -> :ok
        {:error, reason} -> Mix.shell().error("corpus cleanup failed: #{inspect(reason)}")
      end
    end
  end
end
