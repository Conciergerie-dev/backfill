# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Telemetry do
  @moduledoc """
  Telemetry helpers for Backfill document and policy events.

  Provides functions to emit telemetry events for:
  - Document ingestion: `[:backfill, :document, :ingested]`
  - Policy enqueue: `[:backfill, :policy, :enqueued]`

  These counters can be monitored to detect mismatches between ingested
  documents and policy execution, helping identify missing policy coverage.
  """

  @doc """
  Emit telemetry when a document is ingested.

  ## Metadata
  - `document_type` - String type of document (e.g., "invoice", "payment")
  - `document_id` - UUID of the ingested document
  - `tenant_id` - UUID of the tenant

  ## Example

      Backfill.Telemetry.document_ingested("invoice", document.id, tenant.id)

  """
  @spec document_ingested(String.t(), String.t() | Ecto.UUID.t(), String.t() | Ecto.UUID.t()) ::
          :ok
  def document_ingested(document_type, document_id, tenant_id) do
    :telemetry.execute(
      [:backfill, :document, :ingested],
      %{count: 1},
      %{
        document_type: document_type,
        document_id: to_string(document_id),
        tenant_id: to_string(tenant_id)
      }
    )
  end

  @doc """
  Emit telemetry when policy execution is enqueued for a document version.

  ## Metadata
  - `document_type` - String type of document (e.g., "invoice", "payment")
  - `version_id` - UUID of the canonical version
  - `tenant_id` - UUID of the tenant

  ## Example

      Backfill.Telemetry.policy_enqueued("invoice", version.id, tenant.id)

  """
  @spec policy_enqueued(String.t(), String.t() | Ecto.UUID.t(), String.t() | Ecto.UUID.t()) :: :ok
  def policy_enqueued(document_type, version_id, tenant_id) do
    :telemetry.execute(
      [:backfill, :policy, :enqueued],
      %{count: 1},
      %{
        document_type: document_type,
        version_id: to_string(version_id),
        tenant_id: to_string(tenant_id)
      }
    )
  end

  @doc """
  Emits a structured currency-safety counter.

  Dashboards and alerts can subscribe to the currency events listed by `events/0`.
  """
  @spec currency_event(atom(), map()) :: :ok
  def currency_event(event, metadata \\ %{})

  def currency_event(event, metadata)
      when event in [
             :unknown_currency,
             :missing_exponent,
             :missing_rate,
             :stale_rate,
             :mixed_aggregation_prevented,
             :currency_coercion_prevented,
             :legacy_unresolved_journal_entry,
             :compatibility_default_used
           ] and is_map(metadata) do
    :telemetry.execute([:backfill, :currency, event], %{count: 1}, metadata)
  end

  @doc """
  Returns the list of telemetry events emitted by this module.

  Useful for metrics setup and monitoring configuration.
  """
  @spec events() :: [[atom()]]
  def events do
    [
      [:backfill, :document, :ingested],
      [:backfill, :policy, :enqueued],
      [:backfill, :currency, :unknown_currency],
      [:backfill, :currency, :missing_exponent],
      [:backfill, :currency, :missing_rate],
      [:backfill, :currency, :stale_rate],
      [:backfill, :currency, :mixed_aggregation_prevented],
      [:backfill, :currency, :currency_coercion_prevented],
      [:backfill, :currency, :legacy_unresolved_journal_entry],
      [:backfill, :currency, :compatibility_default_used]
    ]
  end
end
