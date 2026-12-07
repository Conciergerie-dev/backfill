# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.QuoteReactor do
  @moduledoc """
  Ash Reactor for processing inbound quote data.

  Orchestrates the pipeline: payload validation → canonical transformation → persistence
  → version creation → policy execution.
  Returns document metadata including payload hash for deduplication.
  """
  use Ash.Reactor

  alias Ash
  alias Backfill.Canonical.Quote, as: QuoteStruct
  alias Backfill.Documents.Hash
  alias Backfill.Documents.LinesPersistence
  alias Backfill.Documents.Versioning
  alias Backfill.Inbound.Finance.ReactorHelpers
  alias Backfill.Inbound.Payloads.Quote, as: QuotePayload
  alias Backfill.Platform.EntitySerializer
  alias Backfill.Resources.Finance.Quote

  input(:tenant)
  input(:payload)

  step :validate_payload do
    argument(:payload, input(:payload))
    run(&validate_payload/2)
  end

  step :build_canonical do
    argument(:payload, result(:validate_payload))
    run(&build_canonical/2)
  end

  step :canonical_map do
    argument(:canonical, result(:build_canonical))
    run(&canonical_map/2)
  end

  step :persist_document do
    argument(:tenant, input(:tenant))
    argument(:canonical, result(:build_canonical))
    run(&persist_document/2)
  end

  step :persist_version do
    argument(:tenant, input(:tenant))
    argument(:document, result(:persist_document))
    argument(:canonical, result(:build_canonical))
    argument(:payload_map, result(:canonical_map))
    run(&persist_version/2)
  end

  step :persist_lines do
    argument(:tenant, input(:tenant))
    argument(:document, result(:persist_document))
    argument(:version, result(:persist_version))
    argument(:canonical, result(:build_canonical))
    run(&persist_lines/2)
  end

  step :enqueue_policies do
    argument(:tenant, input(:tenant))
    argument(:version, result(:persist_version))
    run(&enqueue_policies/2)
  end

  step :result do
    argument(:document, result(:persist_document))
    argument(:version, result(:persist_version))
    argument(:payload_map, result(:canonical_map))
    run(&return_result/2)
  end

  defp validate_payload(%{payload: payload}, _ctx) do
    case QuotePayload.validate(payload) do
      {:ok, validated} -> {:ok, validated}
      {:error, reason} -> {:error, {:invalid_payload, reason}}
    end
  end

  defp build_canonical(%{payload: payload}, _ctx) do
    {:ok, QuoteStruct.from_payload(payload)}
  end

  defp canonical_map(%{canonical: canonical}, _ctx) do
    {:ok, QuoteStruct.to_map(canonical)}
  end

  defp persist_document(%{tenant: tenant, canonical: canonical}, ctx) do
    actor = Map.get(ctx, :actor)
    opts = ReactorHelpers.ash_opts(tenant.id, actor)

    attrs = %{
      tenant_id: tenant.id,
      connection_id: canonical.connection_id,
      source_system: canonical.source_system,
      source_id: canonical.source_id,
      document_number: canonical.document_number,
      customer_id: canonical.customer_id,
      status: canonical.status,
      approval_status: canonical.approval_status,
      currency: canonical.currency,
      total_amount: canonical.total_amount,
      issued_at: canonical.issued_at,
      expires_at: canonical.expires_at,
      metadata: canonical.metadata
    }

    case Quote
         |> Ash.Changeset.for_create(:ingest, attrs, opts)
         |> Ash.create(opts) do
      {:ok, document} -> {:ok, document}
      {:error, reason} -> {:error, {:persistence_failed, reason}}
    end
  end

  defp return_result(%{document: document, version: version, payload_map: payload_map}, _ctx) do
    {:ok,
     %{
       document_type: "quote",
       document_id: document.id,
       document_version_id: version.id,
       payload_hash: Hash.compute_hash(payload_map)
     }}
  end

  defp persist_version(
         %{tenant: tenant, document: document, canonical: canonical, payload_map: payload_map},
         ctx
       ) do
    actor = Map.get(ctx, :actor)

    version_opts =
      ReactorHelpers.initial_version_opts(actor)
      |> Keyword.merge(
        payload_map: payload_map,
        canonical: Map.from_struct(canonical)
      )

    Versioning.create_version(document, "quote", tenant.id, version_opts)
  end

  defp persist_lines(
         %{tenant: tenant, document: document, version: version, canonical: canonical},
         ctx
       ) do
    actor = Map.get(ctx, :actor)
    lines = Enum.map(canonical.line_items, &EntitySerializer.to_map/1)

    opts = if actor, do: [authorize?: false, actor: actor], else: [authorize?: false]

    case LinesPersistence.persist_lines(tenant.id, document.id, version.id, lines, opts) do
      {:ok, _} = ok -> ok
      {:error, reason} -> {:error, {:persistence_failed, reason}}
    end
  end

  defp enqueue_policies(%{tenant: tenant, version: version}, _ctx) do
    case Versioning.enqueue_policies(version, tenant.id) do
      {:ok, version} -> {:ok, version}
      {:error, reason} -> {:error, {:persistence_failed, reason}}
    end
  end
end
