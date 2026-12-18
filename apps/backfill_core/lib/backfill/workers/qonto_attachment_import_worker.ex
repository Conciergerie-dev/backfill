# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.QontoAttachmentImportWorker do
  @moduledoc """
  Brings the attachments of Qonto transactions into the inbox (`Backfill.Documents.QontoAttachments`).

  Runs across tenants every six hours, then per tenant in batches: a full batch schedules
  the next one a minute later, so the history is caught up without a burst on Qonto. A
  throttled or failing Qonto stops the batch; the next run starts over where it stopped.
  """
  use Oban.Worker,
    queue: :imports,
    max_attempts: 3,
    unique: [
      period: :infinity,
      fields: [:worker, :args],
      states: [:available, :scheduled, :retryable]
    ],
    tags: ["imports", "qonto_attachments"]

  import Ecto.Query

  alias Backfill.Connectors.Imports
  alias Backfill.Documents.QontoAttachments
  alias Backfill.Repo
  alias Backfill.Resources.TenantConnection
  alias Backfill.Tenants

  require Logger

  @batch 25

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"all_tenants" => true}}) do
    # Tenant connections sit behind row-level security: each tenant job looks for its own.
    Enum.each(Tenants.list_tenants(), fn tenant ->
      tenant_id = to_string(tenant.id)
      %{tenant_id: tenant_id} |> new(meta: %{tenant_id: tenant_id}) |> Oban.insert()
    end)

    :ok
  end

  def perform(%Oban.Job{args: %{"tenant_id" => tenant_id}}) do
    Backfill.TenantContext.with(tenant_id, fn ->
      case Tenants.get_tenant(tenant_id) do
        {:ok, tenant} -> run(tenant, connection(tenant_id))
        {:error, _reason} -> {:cancel, :tenant_not_found}
      end
    end)
  end

  defp run(_tenant, nil), do: :ok

  defp run(tenant, %TenantConnection{} = connection) do
    pending = QontoAttachments.pending(tenant.id, @batch)

    list = fn txn -> Imports.attachments(tenant.id, connection.id, txn.source_id) end

    outcome =
      Enum.reduce_while(pending, :ok, fn txn, :ok ->
        case QontoAttachments.import(tenant, txn, list, &QontoAttachments.download/1) do
          {:ok, _counts} ->
            {:cont, :ok}

          {:error, reason} ->
            Logger.warning("Qonto attachments: import stopped (#{code(reason)})")
            {:halt, :stopped}
        end
      end)

    if outcome == :ok and length(pending) == @batch do
      %{tenant_id: tenant.id}
      |> new(schedule_in: 60, meta: %{tenant_id: tenant.id})
      |> Oban.insert()
    end

    :ok
  end

  defp connection(tenant_id) do
    Repo.with_tenant(tenant_id, fn ->
      TenantConnection
      |> where([c], c.tenant_id == ^tenant_id and c.connector == "qonto" and c.enabled == true)
      |> order_by([c], asc: c.inserted_at)
      |> limit(1)
      |> Repo.one()
    end)
  end

  defp code(%Backfill.Connectors.Error{kind: kind}), do: kind
  defp code(reason) when is_atom(reason), do: reason
  defp code(_reason), do: :error
end
