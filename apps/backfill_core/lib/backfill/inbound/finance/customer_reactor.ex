# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.CustomerReactor do
  @moduledoc """
  Ash Reactor for processing inbound customer data.

  Orchestrates the pipeline: payload validation → canonical transformation → persistence.
  Returns document metadata including payload hash for deduplication.
  """
  use Ash.Reactor

  alias Ash
  alias Backfill.Canonical.Customer, as: CustomerStruct
  alias Backfill.Documents.Hash
  alias Backfill.Inbound.Payloads.Customer, as: CustomerPayload
  alias Backfill.Resources.Finance.Customer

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
    case CustomerPayload.validate(payload) do
      {:ok, validated} -> {:ok, validated}
      {:error, reason} -> {:error, {:invalid_payload, reason}}
    end
  end

  defp build_canonical(%{payload: payload}, _ctx) do
    {:ok, CustomerStruct.from_payload(payload)}
  end

  defp canonical_map(%{canonical: canonical}, _ctx) do
    {:ok, CustomerStruct.to_map(canonical)}
  end

  defp persist_document(%{tenant: tenant, canonical_map: canonical_map}, _ctx) do
    args = %{tenant_id: tenant.id, canonical: canonical_map}

    changeset =
      Customer
      |> Ash.Changeset.new()
      |> Ash.Changeset.set_arguments(args)
      |> Ash.Changeset.for_create(:ingest, %{})

    case Ash.create(changeset, tenant: tenant.id, authorize?: false) do
      {:ok, document} -> {:ok, document}
      {:error, reason} -> {:error, {:persistence_failed, reason}}
    end
  end

  defp return_result(%{document: document, payload_map: payload_map}, _ctx) do
    {:ok,
     %{
       document_type: "customer",
       document_id: document.id,
       document_version_id: nil,
       payload_hash: Hash.compute_hash(payload_map)
     }}
  end
end
