# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.RefundReceipts.Payloads do
  @moduledoc false

  require Ash.Query

  alias Backfill.Domains.Document
  alias Backfill.Resources.CanonicalVersion

  def fetch_latest_payloads([], _tenant_id, _actor), do: %{}

  def fetch_latest_payloads(receipts, tenant_id, actor) do
    receipts
    |> Enum.map(& &1.id)
    |> fetch_payload_map(tenant_id, actor)
  end

  def fetch_latest_payload(receipt_id, tenant_id, actor) do
    case Document.get_latest_document_version(receipt_id, actor: actor, tenant: tenant_id) do
      {:ok, nil} -> %{}
      {:ok, version} -> version.payload || %{}
      {:error, _reason} -> %{}
    end
  end

  defp fetch_payload_map([], _tenant_id, _actor), do: %{}

  defp fetch_payload_map(document_ids, tenant_id, actor) do
    CanonicalVersion
    |> Ash.Query.filter(
      document_id in ^document_ids and latest == true and
        document_type in ["finance.refund_receipt", "refund_receipt"]
    )
    |> Ash.read!(actor: actor, tenant: tenant_id)
    |> Map.new(fn version -> {version.document_id, version.payload || %{}} end)
  end
end
