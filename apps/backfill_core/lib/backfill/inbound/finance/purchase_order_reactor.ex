# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.PurchaseOrderReactor do
  @moduledoc """
  Ash Reactor for processing inbound purchase order data.

  Orchestrates the pipeline: payload validation → canonical transformation → persistence
  → version creation → policy execution.
  Returns document metadata including payload hash for deduplication.
  """
  use Ash.Reactor

  alias Ash
  alias Backfill.Canonical.PurchaseOrder, as: POStruct
  alias Backfill.Documents.Hash
  alias Backfill.Documents.LinesPersistence
  alias Backfill.Documents.Versioning
  alias Backfill.Inbound.Finance.ReactorHelpers
  alias Backfill.Inbound.Payloads.PurchaseOrder, as: POPayload
  alias Backfill.Platform.EntitySerializer
  alias Backfill.Resources.Finance.PurchaseOrder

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
    case POPayload.validate(payload) do
      {:ok, validated} -> {:ok, validated}
      {:error, reason} -> {:error, {:invalid_payload, reason}}
    end
  end

  defp build_canonical(%{payload: payload}, _ctx) do
    {:ok, POStruct.from_payload(payload)}
  end

  defp canonical_map(%{canonical: canonical}, _ctx) do
    {:ok, POStruct.to_map(canonical)}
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
      vendor_id: canonical.vendor_id,
      status: canonical.status,
      currency: canonical.currency,
      total_amount: canonical.total_amount,
      issued_at: canonical.issued_at,
      expected_date: canonical.expected_date,
      metadata: canonical.metadata
    }

    case PurchaseOrder
         |> Ash.Changeset.for_create(:ingest, attrs, opts)
         |> Ash.create(opts) do
      {:ok, document} -> {:ok, document}
      {:error, reason} -> {:error, {:persistence_failed, reason}}
    end
  end

  defp return_result(%{document: document, version: version, payload_map: payload_map}, _ctx) do
    {:ok,
     %{
       document_type: "purchase_order",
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

    Versioning.create_version(document, "purchase_order", tenant.id, version_opts)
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
