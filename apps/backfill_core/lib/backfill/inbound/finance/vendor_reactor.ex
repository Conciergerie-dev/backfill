# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.VendorReactor do
  @moduledoc """
  Ash Reactor for processing inbound vendor data.

  Orchestrates the pipeline: payload validation → canonical transformation →
  persistence. Persists through the `Vendor` resource's `:ingest` action, which
  upserts on `:source_identity`. Returns document metadata including payload hash
  for deduplication, matching the shape the connector canonical-ingest dispatcher
  and `ReactorHelpers` expect.
  """
  use Ash.Reactor

  alias Backfill.Canonical.Vendor, as: VendorStruct
  alias Backfill.Documents.Hash
  alias Backfill.Inbound.Payloads.Vendor, as: VendorPayload
  alias Backfill.Resources.Finance.Vendor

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
    argument(:canonical_map, result(:canonical_map))
    run(&persist_document/2)
  end

  step :result do
    argument(:document, result(:persist_document))
    argument(:payload_map, result(:canonical_map))
    run(&return_result/2)
  end

  defp validate_payload(%{payload: payload}, _ctx) do
    case VendorPayload.validate(payload) do
      {:ok, validated} -> {:ok, validated}
      {:error, reason} -> {:error, {:invalid_payload, reason}}
    end
  end

  defp build_canonical(%{payload: payload}, _ctx) do
    {:ok, VendorStruct.from_payload(payload)}
  end

  defp canonical_map(%{canonical: canonical}, _ctx) do
    {:ok, VendorStruct.to_map(canonical)}
  end

  defp persist_document(%{tenant: tenant, canonical_map: canonical_map}, _ctx) do
    require Logger

    # The Vendor `:ingest` action maps the `canonical` argument to attributes and
    # upserts on `:source_identity`. tenant_id is an accepted attribute; the
    # canonical change reads it back to stamp source identity.
    case Vendor
         |> Ash.Changeset.for_create(:ingest, %{tenant_id: tenant.id, canonical: canonical_map})
         |> Ash.create(tenant: tenant.id, authorize?: false) do
      {:ok, document} ->
        {:ok, document}

      {:error, reason} ->
        Logger.warning("[VendorReactor] Failed to persist vendor: #{inspect(reason)}")
        {:error, {:persistence_failed, reason}}
    end
  end

  defp return_result(%{document: document, payload_map: payload_map}, _ctx) do
    {:ok,
     %{
       document_type: "vendor",
       document_id: document.id,
       document_version_id: nil,
       payload_hash: Hash.compute_hash(payload_map)
     }}
  end
end
