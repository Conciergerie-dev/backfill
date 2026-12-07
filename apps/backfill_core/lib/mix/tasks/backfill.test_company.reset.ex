# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.TestCompany.Reset do
  @moduledoc "Replaces a scenario-created company with a fresh scenario run."
  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Testing.Company

  @shortdoc "Resets a scenario test company"

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    {opts, positional} =
      OptionParser.parse!(args,
        strict: [scenario: :string, email: :string, evidence: :string, json: :boolean]
      )

    tenant_id = List.first(positional) || Mix.raise("tenant ID is required")
    scenario_id = opts[:scenario] || Mix.raise("--scenario is required")

    runner_opts =
      [email: opts[:email], evidence_dir: opts[:evidence]]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    case Company.reset(tenant_id, scenario_id, runner_opts) do
      {:ok, result} ->
        payload = %{
          previous_tenant_id: tenant_id,
          tenant_id: result.context.tenant.id,
          run_id: result.context.run_id,
          evidence: result.paths
        }

        if opts[:json] do
          Mix.shell().info(Jason.encode!(payload, pretty: true))
        else
          Mix.shell().info("Reset #{tenant_id} as #{payload.tenant_id}")
        end

      {:error, reason} ->
        Mix.raise("unable to reset company: #{inspect(reason)}")
    end
  end
end
