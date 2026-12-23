# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.QontoAutomationWorker do
  @moduledoc "Fork: runs `Backfill.Finance.QontoAutomation` every hour, one job per company."
  use Oban.Worker,
    queue: :ledger,
    max_attempts: 3,
    priority: 3,
    unique: [
      period: :infinity,
      fields: [:worker, :args],
      states: [:available, :scheduled, :executing, :retryable]
    ],
    tags: ["ledger", "qonto_automation"]

  alias Backfill.Finance.QontoAutomation
  alias Backfill.TenantContext
  alias Backfill.Tenants

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"all_tenants" => true}}) do
    for tenant_id <- Tenants.list_ids() do
      %{tenant_id: tenant_id} |> new(meta: %{tenant_id: tenant_id}) |> Oban.insert!()
    end

    :ok
  end

  def perform(%Oban.Job{args: %{"tenant_id" => tenant_id} = args}) do
    TenantContext.with(tenant_id, fn ->
      case Tenants.get_tenant(tenant_id) do
        {:ok, tenant} ->
          QontoAutomation.run(tenant, existing: args["existing"] == true)
          :ok

        {:error, _reason} ->
          {:cancel, :tenant_not_found}
      end
    end)
  end
end
