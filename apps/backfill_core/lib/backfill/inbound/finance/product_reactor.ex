# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.ProductReactor do
  @moduledoc """
  Ash Reactor for processing inbound product data.

  Orchestrates the pipeline: payload validation → canonical transformation → persistence.
  Returns document metadata including payload hash for deduplication.
  """
  use Ash.Reactor

  alias Backfill.Canonical.Item, as: CanonicalItem
  alias Backfill.Contracts.Surface.Item, as: ItemContract
  alias Backfill.Contracts.Validator, as: ContractValidator
  alias Backfill.Documents.Hash
  alias Backfill.Inbound.Payloads.Product, as: ProductPayload
  alias Backfill.Resources.Finance.Item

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

  step :validate_canonical do
    argument(:canonical_map, result(:canonical_map))
    run(&validate_canonical/2)
  end

  step :persist_document do
    argument(:tenant, input(:tenant))
    argument(:canonical_map, result(:validate_canonical))
    run(&persist_document/2)
  end

  step :result do
    argument(:document, result(:persist_document))
    argument(:payload_map, result(:validate_canonical))
    run(&return_result/2)
  end

  defp validate_payload(%{payload: payload}, _ctx) do
    case ProductPayload.validate(payload) do
      {:ok, validated} -> {:ok, validated}
      {:error, reason} -> {:error, {:invalid_payload, reason}}
    end
  end

  defp build_canonical(%{payload: payload}, _ctx) do
    {:ok, CanonicalItem.from_payload(payload)}
  end

  defp canonical_map(%{canonical: canonical}, _ctx) do
    {:ok, CanonicalItem.to_map(canonical)}
  end

  defp validate_canonical(%{canonical_map: canonical_map}, _ctx) do
    portable_map = portable_contract_map(canonical_map)

    case ContractValidator.validate(ItemContract, portable_map) do
      :ok -> {:ok, canonical_map}
      {:error, errors} -> {:error, {:invalid_canonical, errors}}
    end
  end

  defp persist_document(%{tenant: tenant, canonical_map: canonical_map}, _ctx) do
    args = %{tenant_id: tenant.id, canonical: canonical_map}

    changeset =
      Item
      |> Ash.Changeset.new()
      |> Ash.Changeset.set_arguments(args)
      |> Ash.Changeset.for_create(:ingest, %{})

    case Ash.create(changeset, tenant: tenant.id) do
      {:ok, document} -> {:ok, document}
      {:error, reason} -> {:error, {:persistence_failed, reason}}
    end
  end

  defp return_result(%{document: document, payload_map: payload_map}, _ctx) do
    {:ok,
     %{
       document_type: "product",
       document_id: document.id,
       document_version_id: nil,
       payload_hash: Hash.compute_hash(payload_map)
     }}
  end

  defp portable_contract_map(canonical_map) do
    ItemContract.fields(:portable)
    |> Enum.reduce(%{}, fn field, acc ->
      key = Atom.to_string(field.name)

      case Map.fetch(canonical_map, key) do
        {:ok, value} -> Map.put(acc, key, value)
        :error -> acc
      end
    end)
  end
end
