# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.TestCompany.Verify do
  @moduledoc "Runs a production-path scenario and removes its ephemeral company."
  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Testing.Company

  @shortdoc "Verify a scenario through production paths"

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    {opts, positional} =
      OptionParser.parse!(args, strict: [evidence: :string, json: :boolean])

    scenario_id = List.first(positional) || Mix.raise("scenario ID is required")
    evidence_dir = opts[:evidence] || Mix.raise("--evidence is required")

    case Company.create(scenario_id, evidence_dir: evidence_dir) do
      {:ok, result} ->
        with_cleanup(result, fn -> report_success!(result, scenario_id, opts[:json]) end)

      {:error, {reason, %{context: _context} = result}} ->
        with_cleanup(result, fn ->
          Mix.raise("scenario verification failed: #{inspect(reason)}")
        end)

      {:error, reason} ->
        Mix.raise("scenario verification failed: #{inspect(reason)}")
    end
  end

  defp report_success!(result, scenario_id, json?) do
    status = result.evidence["status"]

    if status != "passed" do
      Mix.raise("scenario verification failed with evidence status #{inspect(status)}")
    end

    output = %{
      status: status,
      scenario_id: scenario_id,
      scenario_hash: result.context.scenario.hash,
      evidence: result.paths
    }

    Mix.shell().info(
      if(json?, do: Jason.encode!(output, pretty: true), else: "Scenario #{scenario_id} passed")
    )
  end

  defp with_cleanup(result, function) do
    tenant_id = result.context.tenant && result.context.tenant.id

    try do
      function.()
    after
      if tenant_id do
        case Company.destroy(tenant_id) do
          :ok -> :ok
          {:error, reason} -> Mix.shell().error("scenario cleanup failed: #{inspect(reason)}")
        end
      end
    end
  end
end
