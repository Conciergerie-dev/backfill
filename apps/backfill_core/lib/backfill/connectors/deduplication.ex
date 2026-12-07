# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Deduplication do
  @moduledoc """
  Generic deduplication logic for inbound connector events.

  Uses the realtime_import_dedup table to track processed events
  and prevent duplicate processing.
  """

  alias Backfill.Domains.Import

  @ttl_days 7

  @doc """
  Checks if an event key has already been processed for the given tenant.
  If not, it creates a record immediately to lock it (optimistic locking).

  ## Parameters
    - tenant_id: The tenant UUID
    - key: The unique key for the event (e.g. "stripe:event:evt_123")
    - payload_hash: Optional hash of the payload for additional verification

  ## Returns
    - `:ok` if event is new (not a duplicate)
    - `{:error, :duplicate}` if event has already been processed
  """
  def check_duplicate(tenant_id, key, payload_hash \\ nil) do
    # First, check if this key already exists
    case Import.list_dedups(query: [filter: [key: key]], tenant: tenant_id) do
      {:ok, []} ->
        # No existing record, create one
        create_dedup_record(tenant_id, key, payload_hash)

      {:ok, [_record | _]} ->
        # Found existing record
        {:error, :duplicate}

      {:error, _reason} ->
        # If we can't read, try to create anyway
        create_dedup_record(tenant_id, key, payload_hash)
    end
  end

  defp create_dedup_record(tenant_id, key, payload_hash) do
    expires_at = DateTime.utc_now() |> DateTime.add(@ttl_days, :day)

    attrs = %{
      tenant_id: tenant_id,
      key: key,
      payload_hash: payload_hash,
      received_at: DateTime.utc_now(),
      expires_at: expires_at
    }

    case Import.create_dedup(attrs, tenant: tenant_id) do
      {:ok, _record} -> :ok
      # Err on the side of processing
      {:error, _reason} -> :ok
    end
  end

  @doc """
  Computes a hash of the payload for additional dedup verification.
  """
  def payload_hash(payload) when is_map(payload) do
    payload
    |> Jason.encode!()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  def payload_hash(_), do: nil
end
