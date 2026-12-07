# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.SeedDemo do
  @moduledoc """
  Creates a demo company through the production-path scenario engine.

  The demo is backed by `service_company_usd`: canonical documents flow through
  workflows/reactors, policy jobs create journals, and the run emits evidence.
  There is no fixed tenant UUID, raw tenant cleanup, or handcrafted ledger data.

  ## Usage

      mix backfill.seed_demo
      mix backfill.seed_demo --email reviewer@example.com
      mix backfill.seed_demo --reset
      mix backfill.seed_demo --reset --json
  """

  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Testing.Company

  @shortdoc "Seeds a workflow-backed demo company"
  @scenario_id "service_company_usd"
  @demo_slug "scenario-demo"

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    {opts, _positional} =
      OptionParser.parse!(args, strict: [reset: :boolean, email: :string, json: :boolean])

    existing = Enum.find(Company.list(), &(&1.slug == @demo_slug))
    maybe_destroy_existing(existing, opts[:reset])

    if existing && !opts[:reset] do
      render_existing(existing, opts[:json])
    else
      create_demo(opts)
    end
  end

  defp maybe_destroy_existing(nil, _reset?), do: :ok
  defp maybe_destroy_existing(_existing, reset?) when reset? in [nil, false], do: :ok

  defp maybe_destroy_existing(existing, true) do
    case Company.destroy(existing.tenant_id) do
      :ok -> :ok
      {:error, reason} -> Mix.raise("unable to reset demo company: #{inspect(reason)}")
    end
  end

  defp create_demo(opts) do
    runner_opts =
      [
        slug: @demo_slug,
        name: "Wavelength Labs",
        email: opts[:email]
      ]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    case Company.create(@scenario_id, runner_opts) do
      {:ok, result} -> render_created(result, opts[:json])
      {:error, reason} -> Mix.raise("unable to create demo company: #{inspect(reason)}")
    end
  end

  defp render_existing(company, true) do
    Mix.shell().info(Jason.encode!(Map.put(company, :existing, true), pretty: true))
  end

  defp render_existing(company, _json?) do
    Mix.shell().info("Demo company already exists: #{company.name} (#{company.tenant_id})")
    Mix.shell().info("Use --reset to replace it through the scenario engine.")
  end

  defp render_created(result, true) do
    context = result.context

    Mix.shell().info(
      Jason.encode!(
        %{
          tenant_id: context.tenant.id,
          name: context.tenant.name,
          slug: context.tenant.slug,
          run_id: context.run_id,
          scenario_hash: context.scenario.hash,
          evidence: result.paths
        },
        pretty: true
      )
    )
  end

  defp render_created(result, _json?) do
    Mix.shell().info("Demo account ready: #{result.context.tenant.name}")
    Mix.shell().info("Tenant: #{result.context.tenant.id}")
    Mix.shell().info("Evidence: #{result.paths.manifest}")
  end
end
