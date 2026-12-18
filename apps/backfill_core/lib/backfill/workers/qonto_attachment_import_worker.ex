# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.QontoAttachmentImportWorker do
  @moduledoc """
  Brings the attachments of Qonto transactions into the inbox (`Backfill.Documents.QontoAttachments`).

  Runs across tenants every six hours for newly synced transactions with attachments, and
  once nightly (`mode: "recheck"`) across outflows of the last 90 days still missing an
  upload, paginated by `(posted_at, id)` in batches of 25 spaced a minute apart. A
  throttled or failing Qonto stops the batch cleanly without advancing past the failure.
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
  # Stay under ConnectorRateLimitBudget (10 req/s per connection) and Qonto's 15 req/s limit.
  @min_request_interval_ms 125

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"all_tenants" => true, "mode" => "recheck"}}) do
    enqueue_all_tenants(%{mode: "recheck"})
  end

  def perform(%Oban.Job{args: %{"all_tenants" => true} = args})
      when not is_map_key(args, "mode") do
    enqueue_all_tenants(%{})
  end

  def perform(%Oban.Job{args: %{"tenant_id" => tenant_id, "mode" => "recheck"} = args}) do
    case parse_cursor(Map.get(args, "cursor")) do
      {:ok, cursor} ->
        with_tenant(tenant_id, fn tenant, conn -> run_recheck(tenant, conn, cursor) end)

      :error ->
        {:cancel, :invalid_cursor}
    end
  end

  def perform(%Oban.Job{args: %{"tenant_id" => tenant_id} = args})
      when not is_map_key(args, "mode") do
    with_tenant(tenant_id, &run/2)
  end

  defp enqueue_all_tenants(extra_args) do
    # Tenant connections sit behind row-level security: each tenant job looks for its own.
    Enum.each(Tenants.list_tenants(), fn tenant ->
      tenant_id = to_string(tenant.id)

      extra_args
      |> Map.put(:tenant_id, tenant_id)
      |> new(meta: %{tenant_id: tenant_id})
      |> Oban.insert()
    end)

    :ok
  end

  defp with_tenant(tenant_id, fun) do
    Backfill.TenantContext.with(tenant_id, fn ->
      case Tenants.get_tenant(tenant_id) do
        {:ok, tenant} -> fun.(tenant, connection(tenant_id))
        {:error, _reason} -> {:cancel, :tenant_not_found}
      end
    end)
  end

  defp run(_tenant, nil), do: :ok

  defp run(tenant, %TenantConnection{} = connection) do
    pending = QontoAttachments.pending(tenant.id, @batch)

    case import_batch(tenant, connection, pending) do
      {:ok, imported} when imported > 0 and length(pending) == @batch ->
        %{tenant_id: tenant.id}
        |> new(schedule_in: 60, meta: %{tenant_id: tenant.id})
        |> Oban.insert()

      _stopped_or_no_progress ->
        :ok
    end

    :ok
  end

  defp run_recheck(_tenant, nil, _cursor), do: :ok

  defp run_recheck(tenant, %TenantConnection{} = connection, cursor) do
    batch = QontoAttachments.missing_attachments(tenant.id, @batch, after: cursor)

    case import_batch(tenant, connection, batch) do
      {:ok, _imported} when length(batch) == @batch ->
        last = List.last(batch)

        %{
          tenant_id: tenant.id,
          mode: "recheck",
          cursor: %{"posted_at" => DateTime.to_iso8601(last.posted_at), "id" => last.id}
        }
        |> new(schedule_in: 60, meta: %{tenant_id: tenant.id})
        |> Oban.insert()

      _stopped_or_done ->
        :ok
    end

    :ok
  end

  defp import_batch(tenant, connection, transactions) do
    list = fn txn ->
      Imports.attachments(tenant.id, connection.id, txn.source_id, http: http_opts())
    end

    transactions
    |> Enum.reduce_while({:ok, 0, nil}, fn txn, {:ok, imported, next_at} ->
      wait_until(next_at)

      case QontoAttachments.import(tenant, txn, list, &QontoAttachments.download/1) do
        {:ok, counts} ->
          {:cont, {:ok, imported + counts.created + counts.linked, next_request_at()}}

        {:error, reason} ->
          Logger.warning("Qonto attachments: import stopped (#{code(reason)})",
            tenant_id: tenant.id,
            bank_transaction_id: txn.id
          )

          {:halt, :stopped}
      end
    end)
    |> case do
      {:ok, imported, _next_at} -> {:ok, imported}
      :stopped -> :stopped
    end
  end

  defp wait_until(nil), do: :ok

  defp wait_until(target_ms) do
    wait_ms = target_ms - System.monotonic_time(:millisecond)
    if wait_ms > 0, do: Process.sleep(wait_ms), else: :ok
  end

  defp next_request_at, do: System.monotonic_time(:millisecond) + @min_request_interval_ms

  defp parse_cursor(nil), do: {:ok, nil}

  defp parse_cursor(%{"posted_at" => iso, "id" => id}) when is_binary(iso) and is_binary(id) do
    with {:ok, posted_at, _offset} <- DateTime.from_iso8601(iso),
         {:ok, uuid} <- Ecto.UUID.cast(id) do
      {:ok, {posted_at, uuid}}
    else
      _invalid -> :error
    end
  end

  defp parse_cursor(_invalid), do: :error

  defp connection(tenant_id) do
    Repo.with_tenant(tenant_id, fn ->
      TenantConnection
      |> where([c], c.tenant_id == ^tenant_id and c.connector == "qonto" and c.enabled == true)
      |> order_by([c], asc: c.inserted_at)
      |> limit(1)
      |> Repo.one()
    end)
  end

  defp http_opts do
    :backfill_core
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:http, [])
  end

  defp code(%Backfill.Connectors.Error{kind: kind}), do: kind
  defp code(reason) when is_atom(reason), do: reason
  defp code(_reason), do: :error
end
