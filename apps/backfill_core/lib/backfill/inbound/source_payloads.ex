# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.SourcePayloads do
  @moduledoc """
  Centralized module for source payload persistence.

  Provides helpers to build and persist raw source payloads from webhook events
  and API responses. Used by WorkflowRunner's post-ingest hook to automatically
  persist source payloads after successful document ingestion.

  ## Usage

  In a connector workflow, build the source payload map using the helper:

      source_payload = SourcePayloads.from_webhook(:stripe, event)

  Then set it in the context for automatic persistence:

      {:ok, Map.put(payload, :source_payload, source_payload)}

  The WorkflowRunner will automatically persist it after the :ingest step succeeds.
  """

  alias Backfill.Domains.Document

  require Logger

  @doc """
  Builds a source payload map from a webhook event.

  ## Parameters

    * `source` - The source system atom (`:stripe`, `:quickbooks`, etc.)
    * `event` - The raw event/payload map from the source system

  ## Examples

      iex> SourcePayloads.from_webhook(:stripe, %{"id" => "evt_123", "type" => "invoice.paid", ...})
      %{
        raw_payload: %{"id" => "evt_123", "type" => "invoice.paid", ...},
        source_system: "stripe",
        source_event_id: "evt_123",
        source_event_type: "invoice.paid",
        received_at: ~U[2025-12-05 10:00:00Z]
      }

      iex> SourcePayloads.from_webhook(:quickbooks, %{"Id" => "123", ...})
      %{
        raw_payload: %{"Id" => "123", ...},
        source_system: "quickbooks",
        source_event_id: "123",
        source_event_type: nil,
        received_at: ~U[2025-12-05 10:00:00Z]
      }
  """
  def from_webhook(source, event) when is_atom(source) and is_map(event) do
    %{
      raw_payload: event,
      source_system: to_string(source),
      source_event_id: extract_event_id(source, event),
      source_event_type: extract_event_type(source, event),
      received_at: DateTime.utc_now()
    }
  end

  @doc """
  Builds a source payload map from an API response (non-webhook).

  Use this for data fetched via API calls rather than webhook events.

  ## Parameters

    * `source` - The source system atom (`:stripe`, `:quickbooks`, etc.)
    * `data` - The raw API response data
    * `opts` - Optional keyword list:
      * `:object_type` - The type of object (e.g., "invoice", "customer")
      * `:object_id` - The ID of the object

  ## Examples

      iex> SourcePayloads.from_api(:stripe, invoice_data, object_type: "invoice", object_id: "in_123")
      %{
        raw_payload: invoice_data,
        source_system: "stripe",
        source_event_id: "in_123",
        source_event_type: "api.invoice",
        received_at: ~U[2025-12-05 10:00:00Z]
      }
  """
  def from_api(source, data, opts \\ []) when is_atom(source) and is_map(data) do
    object_type = Keyword.get(opts, :object_type)
    object_id = Keyword.get(opts, :object_id)

    %{
      raw_payload: data,
      source_system: to_string(source),
      source_event_id: object_id || extract_object_id(source, data),
      source_event_type: if(object_type, do: "api.#{object_type}", else: nil),
      received_at: DateTime.utc_now()
    }
  end

  @doc """
  Persists a source payload for a canonical version.

  Computes the payload hash, size, and handles version_unique conflicts
  idempotently (returns existing record if already persisted).

  ## Parameters

    * `tenant` - The tenant struct
    * `version` - The canonical version struct (with `:id` field)
    * `source_payload` - The source payload map from `from_webhook/2` or `from_api/3`

  ## Returns

    * `{:ok, source_payload}` - Successfully persisted or already exists
    * `{:error, reason}` - Failed to persist

  ## Examples

      iex> persist(tenant, version, SourcePayloads.from_webhook(:stripe, event))
      {:ok, %SourcePayload{...}}
  """
  def persist(tenant, version, source_payload) when is_map(source_payload) do
    raw_payload = Map.fetch!(source_payload, :raw_payload)
    payload_json = Jason.encode!(raw_payload)
    payload_hash = :crypto.hash(:sha256, payload_json) |> Base.encode16(case: :lower)

    attrs = %{
      tenant_id: tenant.id,
      version_id: version.id,
      source_system: Map.fetch!(source_payload, :source_system),
      source_event_id: Map.get(source_payload, :source_event_id),
      source_event_type: Map.get(source_payload, :source_event_type),
      payload_hash: payload_hash,
      encrypted_payload: raw_payload,
      payload_size: byte_size(payload_json),
      received_at: Map.get(source_payload, :received_at) || DateTime.utc_now()
    }

    attrs
    |> Document.create_source_payload(tenant: tenant.id)
    |> handle_persist_result(tenant, version, attrs)
  end

  def persist(_tenant, _version, nil), do: {:ok, nil}

  defp handle_persist_result({:ok, record}, _tenant, version, attrs) do
    Logger.debug(
      "[SourcePayloads] Persisted source payload for version #{version.id}, " <>
        "size=#{attrs.payload_size}, hash=#{String.slice(attrs.payload_hash, 0..7)}..."
    )

    {:ok, record}
  end

  defp handle_persist_result(
         {:error, %Ash.Error.Invalid{errors: errors}} = error,
         tenant,
         version,
         _attrs
       ) do
    handle_possible_unique_violation(errors, error, tenant, version, &has_unique_violation?/1)
  end

  defp handle_persist_result(
         {:error, %Ash.Error.Unknown{errors: errors}} = error,
         tenant,
         version,
         _attrs
       ) do
    handle_possible_unique_violation(
      errors,
      error,
      tenant,
      version,
      &has_unique_violation_in_unknown?/1
    )
  end

  defp handle_persist_result({:error, reason} = error, _tenant, _version, _attrs) do
    Logger.warning("[SourcePayloads] Failed to persist source payload: #{inspect(reason)}")
    error
  end

  defp handle_possible_unique_violation(errors, original_error, tenant, version, check_fn) do
    if check_fn.(errors) do
      fetch_existing_or_error(tenant, version, original_error)
    else
      Logger.warning("[SourcePayloads] Failed to persist source payload: #{inspect(errors)}")
      original_error
    end
  end

  defp fetch_existing_or_error(tenant, version, original_error) do
    Logger.debug("[SourcePayloads] Source payload already exists for version #{version.id}")

    case Document.get_source_payload_for_version(version.id, tenant: tenant.id) do
      {:ok, existing} -> {:ok, existing}
      _error -> original_error
    end
  end

  # Private helpers

  defp extract_event_id(:stripe, event), do: Map.get(event, "id")
  defp extract_event_id(:quickbooks, event), do: Map.get(event, "Id") || Map.get(event, "id")
  defp extract_event_id(_source, event), do: Map.get(event, "id") || Map.get(event, "Id")

  defp extract_event_type(:stripe, event), do: Map.get(event, "type")

  defp extract_event_type(:quickbooks, event) do
    # QuickBooks events typically come from webhooks with operation type
    Map.get(event, "operation") || Map.get(event, "eventType")
  end

  defp extract_event_type(_source, event) do
    Map.get(event, "type") || Map.get(event, "eventType")
  end

  defp extract_object_id(:stripe, data), do: Map.get(data, "id")
  defp extract_object_id(:quickbooks, data), do: Map.get(data, "Id") || Map.get(data, "id")
  defp extract_object_id(_source, data), do: Map.get(data, "id") || Map.get(data, "Id")

  defp has_unique_violation?(errors) do
    Enum.any?(errors, fn
      %Ash.Error.Changes.InvalidChanges{message: msg} ->
        String.contains?(to_string(msg), "unique") ||
          String.contains?(to_string(msg), "already")

      %Ash.Error.Invalid.InvalidPrimaryKey{} ->
        true

      error ->
        # Check for Ecto unique constraint errors
        case error do
          %{constraint: constraint} when is_binary(constraint) ->
            String.contains?(constraint, "unique")

          _ ->
            false
        end
    end)
  end

  # Handle Ecto.ConstraintError wrapped in Ash.Error.Unknown.UnknownError
  defp has_unique_violation_in_unknown?(errors) do
    Enum.any?(errors, fn
      %Ash.Error.Unknown.UnknownError{error: error_msg} when is_binary(error_msg) ->
        String.contains?(error_msg, "unique_constraint")

      _ ->
        false
    end)
  end
end
