# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.ScheduledImportReconcilerWorker do
  @moduledoc "Reconciles registered native schedules, including changed release identities."
  use Oban.Worker, queue: :scheduler, max_attempts: 1, priority: 1, tags: ["scheduler"]

  import Ecto.Query
  require Logger

  alias Backfill.Connectors.{Registry, Schedules}
  alias Backfill.Domains.Platform
  alias Backfill.Repo
  alias Backfill.Resources.Tenant
  alias Backfill.TenantContext

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    with {:ok, registrations} <- Registry.configured() do
      keys = Map.keys(registrations)

      tenant_ids =
        Repo.with_cross_tenant_lookup(fn -> Repo.all(from(t in Tenant, select: t.id)) end)

      Enum.each(tenant_ids, &reconcile_tenant(&1, keys))
      :ok
    end
  end

  defp reconcile_tenant(tenant_id, keys) do
    TenantContext.with(tenant_id, fn ->
      Platform.list_connections!(
        tenant: tenant_id,
        authorize?: false,
        query: [filter: [connector: [in: keys]]]
      )
      |> Enum.each(&reconcile_connection/1)
    end)
  end

  defp reconcile_connection(connection) do
    case Schedules.reconcile(connection) do
      {:ok, _count} ->
        :ok

      {:error, reason} ->
        Logger.warning("Native import schedules could not be reconciled",
          connection_id: connection.id,
          reason: inspect(reason)
        )
    end
  end
end
