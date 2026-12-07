# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.BankTransfers.Payloads do
  @moduledoc false

  require Ash.Query

  alias Backfill.Domains.Document
  alias Backfill.Resources.CanonicalVersion

  def fetch_latest_payloads([], _tenant_id, _actor), do: %{}

  def fetch_latest_payloads(bank_transfers, tenant_id, actor) do
    bank_transfers
    |> Enum.map(& &1.id)
    |> fetch_payload_map(tenant_id, actor)
  end

  def fetch_latest_payload(bank_transfer_id, tenant_id, actor) do
    case Document.get_latest_document_version(bank_transfer_id, actor: actor, tenant: tenant_id) do
      {:ok, nil} -> %{}
      {:ok, version} -> version.payload || %{}
      {:error, _} -> %{}
    end
  end

  defp fetch_payload_map([], _tenant_id, _actor), do: %{}

  defp fetch_payload_map(document_ids, tenant_id, actor) do
    CanonicalVersion
    |> Ash.Query.filter(
      document_id in ^document_ids and latest == true and document_type == "finance.bank_transfer"
    )
    |> Ash.read!(actor: actor, tenant: tenant_id)
    |> Map.new(fn version -> {version.document_id, version.payload || %{}} end)
  end
end
