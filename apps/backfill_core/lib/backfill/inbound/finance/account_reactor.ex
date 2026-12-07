# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.AccountReactor do
  @moduledoc """
  Ash Reactor for processing inbound account data.

  Orchestrates the pipeline: payload validation → canonical transformation → persistence.
  Returns document metadata including payload hash for deduplication.
  """
  use Ash.Reactor

  alias Backfill.Canonical.Account, as: AccountStruct
  alias Backfill.Documents.Hash
  alias Backfill.Inbound.Payloads.Account, as: AccountPayload
  alias Backfill.Resources.Finance.Account

  import Backfill.MapUtils, only: [maybe_put: 3]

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
    case AccountPayload.validate(payload) do
      {:ok, validated} -> {:ok, validated}
      {:error, reason} -> {:error, {:invalid_payload, reason}}
    end
  end

  defp build_canonical(%{payload: payload}, _ctx) do
    {:ok, AccountStruct.from_payload(payload)}
  end

  defp canonical_map(%{canonical: canonical}, _ctx) do
    {:ok, AccountStruct.to_map(canonical)}
  end

  defp persist_document(%{tenant: tenant, canonical_map: canonical_map}, _ctx) do
    require Logger

    # Build the arguments for the ingest action
    # connection_id is part of the upsert identity so must be included for matching
    args =
      %{
        tenant_id: tenant.id,
        source_system: canonical_map["source_system"] || "csv_upload",
        source_id: canonical_map["source_id"],
        name: canonical_map["name"],
        code: canonical_map["code"],
        type: canonical_map["type"],
        sub_type: canonical_map["sub_type"],
        description: canonical_map["description"],
        active: canonical_map["active"] != false,
        metadata: canonical_map["metadata"] || %{}
      }
      |> maybe_put(:connection_id, canonical_map["connection_id"])
      |> maybe_put(:slot, canonical_map["slot"])
      |> maybe_put(:parent_account_id, canonical_map["parent_account_id"])

    case Account
         |> Ash.Changeset.for_create(:ingest, args)
         |> Ash.create(tenant: tenant.id) do
      {:ok, document} ->
        {:ok, document}

      {:error, reason} ->
        Logger.warning("[AccountReactor] Failed to persist account: #{inspect(reason)}")
        {:error, {:persistence_failed, reason}}
    end
  end

  defp return_result(%{document: document, payload_map: payload_map}, _ctx) do
    {:ok,
     %{
       document_type: "account",
       document_id: document.id,
       document_version_id: nil,
       payload_hash: Hash.compute_hash(payload_map)
     }}
  end
end
