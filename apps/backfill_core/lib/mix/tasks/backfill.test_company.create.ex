# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.TestCompany.Create do
  @moduledoc "Creates an isolated company from a checked-in scenario pack."
  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Testing.Company

  @shortdoc "Creates a scenario-backed test company"

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    {opts, positional} =
      OptionParser.parse!(args,
        strict: [email: :string, evidence: :string, json: :boolean, name: :string]
      )

    scenario_id = List.first(positional) || Mix.raise("scenario ID is required")

    runner_opts =
      [
        email: opts[:email],
        evidence_dir: opts[:evidence],
        name: opts[:name]
      ]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    case Company.create(scenario_id, runner_opts) do
      {:ok, result} -> render_success(result, opts[:json])
      {:error, reason} -> Mix.raise("scenario company creation failed: #{inspect(reason)}")
    end
  end

  defp render_success(result, true) do
    context = result.context

    Mix.shell().info(
      Jason.encode!(
        %{
          tenant_id: context.tenant.id,
          slug: context.tenant.slug,
          url: (System.get_env("BACKFILL_APP_URL") || "http://localhost:4000") <> "/",
          scenario_id: context.scenario.id,
          scenario_hash: context.scenario.hash,
          run_id: context.run_id,
          evidence: result.paths
        },
        pretty: true
      )
    )
  end

  defp render_success(result, _json?) do
    Mix.shell().info("Created #{result.context.tenant.name}")
    Mix.shell().info("Tenant: #{result.context.tenant.id}")

    Mix.shell().info(
      "URL: #{(System.get_env("BACKFILL_APP_URL") || "http://localhost:4000") <> "/"}"
    )

    Mix.shell().info("Evidence: #{result.paths.manifest}")
  end
end
