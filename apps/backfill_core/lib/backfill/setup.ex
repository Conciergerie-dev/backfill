# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Setup do
  @moduledoc """
  Context module for managing setup progress through the Build Mode checklist.
  """
  import Ecto.Query
  alias Backfill.Policies.AccountingPolicy
  alias Backfill.Policies.Config, as: PolicyConfig
  alias Backfill.Repo
  alias Backfill.Resources.{Finance.Invoice, TenantConnection}
  alias Backfill.Setup.Progress
  alias Backfill.Tenants

  @doc """
  Returns all setup steps ordered by step_number.
  """
  def list_steps do
    Progress
    |> order_by([p], asc: p.step_number)
    |> Repo.all()
  end

  @doc """
  Gets a single step by its key.
  """
  def get_step(step_key) do
    Repo.get_by(Progress, step_key: step_key)
  end

  @doc """
  Gets progress summary (completed count, total count, percentage).
  """
  def get_progress_summary do
    steps = list_steps()
    total = length(steps)
    completed = Enum.count(steps, &(&1.status == "completed"))

    %{
      total: total,
      completed: completed,
      percentage: if(total > 0, do: div(completed * 100, total), else: 0),
      steps: steps
    }
  end

  @doc """
  Marks a step as in progress.
  """
  def mark_in_progress(step_key) when is_binary(step_key) do
    case get_step(step_key) do
      nil ->
        {:error, :not_found}

      step ->
        step
        |> Progress.changeset(%{status: "in_progress"})
        |> Repo.update()
    end
  end

  @doc """
  Marks a step as completed.
  """
  def complete_step(step_key) when is_binary(step_key) do
    case get_step(step_key) do
      nil ->
        {:error, :not_found}

      step ->
        step
        |> Progress.changeset(%{
          status: "completed",
          completed_at: DateTime.utc_now()
        })
        |> Repo.update()
    end
  end

  @doc """
  Resets a step to pending status.
  """
  def reset_step(step_key) when is_binary(step_key) do
    case get_step(step_key) do
      nil ->
        {:error, :not_found}

      step ->
        step
        |> Progress.changeset(%{
          status: "pending",
          completed_at: nil
        })
        |> Repo.update()
    end
  end

  @doc """
  Seeds the initial 8 setup steps.
  This is idempotent - will not create duplicates.
  """
  def seed_initial_steps do
    steps = [
      %{
        step_key: "define_use_case",
        step_number: 1,
        title: "Define Your Use Case",
        description: "Tell us about your business model to get personalized recommendations",
        status: "pending"
      },
      %{
        step_key: "configure_inbound",
        step_number: 2,
        title: "Configure Inbound Connectors",
        description: "Connect your data sources (Stripe, Shopify, etc.)",
        status: "pending"
      },
      %{
        step_key: "setup_oauth",
        step_number: 3,
        title: "Set Up OAuth Apps",
        description: "Configure OAuth credentials for secure connections",
        status: "pending"
      },
      %{
        step_key: "test_inbound",
        step_number: 4,
        title: "Test Inbound Data Flow",
        description: "Verify that data is flowing correctly from your sources",
        status: "pending"
      },
      %{
        step_key: "configure_policies",
        step_number: 5,
        title: "Configure Accounting Policies",
        description: "Set up policies for how documents are processed",
        status: "pending"
      },
      %{
        step_key: "configure_coa",
        step_number: 6,
        title: "Configure Chart of Accounts",
        description: "Set up accounts and assign semantic slots for policy execution",
        status: "pending"
      },
      %{
        step_key: "configure_outbound",
        step_number: 7,
        title: "Configure Outbound Connectors",
        description: "Connect your accounting systems (QuickBooks, NetSuite, etc.)",
        status: "pending"
      },
      %{
        step_key: "test_end_to_end",
        step_number: 8,
        title: "Test End-to-End Flow",
        description: "Run a complete test from source to destination",
        status: "pending"
      },
      %{
        step_key: "security_review",
        step_number: 9,
        title: "Security & Compliance Review",
        description: "Final review of security settings and compliance requirements",
        status: "pending"
      }
    ]

    Enum.each(steps, fn step_attrs ->
      %Progress{}
      |> Progress.changeset(step_attrs)
      |> Repo.insert(on_conflict: :nothing, conflict_target: :step_key)
    end)

    :ok
  end

  @doc """
  Resets all steps to pending (useful for development/testing).
  """
  def reset_all_steps do
    from(p in Progress, update: [set: [status: "pending", completed_at: nil]])
    |> Repo.update_all([])

    :ok
  end

  @doc """
  Automatically updates checklist steps based on actual platform activity.
  """
  def auto_complete_steps do
    activity =
      Enum.map(Tenants.list_ids(), fn tenant_id ->
        Repo.with_tenant(tenant_id, fn ->
          connections = where(TenantConnection, tenant_id: ^tenant_id)

          %{
            invoices: Repo.exists?(where(Invoice, tenant_id: ^tenant_id)),
            inbound: Repo.exists?(from(c in connections, where: like(c.connector, "%inbound%"))),
            outbound:
              Repo.exists?(from(c in connections, where: like(c.connector, "%outbound%"))),
            policies:
              Repo.exists?(
                from(p in AccountingPolicy,
                  where: p.tenant_id == ^tenant_id and p.is_template == false
                )
              ),
            coa: PolicyConfig.check_slot_coverage(tenant_id).assigned > 0
          }
        end)
      end)

    maybe_complete("configure_inbound", Enum.any?(activity, & &1.inbound))
    maybe_complete("test_inbound", Enum.any?(activity, &(&1.inbound and &1.invoices)))
    maybe_complete("configure_outbound", Enum.any?(activity, & &1.outbound))
    maybe_complete("configure_policies", Enum.any?(activity, & &1.policies))
    maybe_complete("configure_coa", Enum.any?(activity, & &1.coa))
  end

  @doc """
  Checks slot coverage for a specific tenant and returns coverage details.

  Returns `{:ok, coverage}` with slot assignment details. There are no required
  "core" slots - slot requirements depend on configured connectors and policies.
  """
  def check_coa_readiness(tenant_id) do
    coverage = PolicyConfig.check_slot_coverage(tenant_id)
    {:ok, coverage}
  end

  defp maybe_complete(step_key, true) do
    case get_step(step_key) do
      %Progress{status: "completed"} ->
        :ok

      %Progress{} ->
        complete_step(step_key)
        :ok

      _ ->
        :ok
    end
  end

  defp maybe_complete(_step_key, false), do: :ok
end
