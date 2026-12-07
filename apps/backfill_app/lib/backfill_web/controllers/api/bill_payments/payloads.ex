# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.BillPayments.Payloads do
  @moduledoc false

  require Ash.Query

  alias Backfill.Domains.Document
  alias Backfill.Resources.CanonicalVersion

  def fetch_latest_payloads([], _tenant_id, _actor), do: %{}

  def fetch_latest_payloads(payments, tenant_id, actor) do
    payments
    |> Enum.map(& &1.id)
    |> fetch_payload_map(tenant_id, actor)
  end

  def fetch_latest_payload(payment_id, tenant_id, actor) do
    case Document.get_latest_document_version(payment_id, actor: actor, tenant: tenant_id) do
      {:ok, %{payload: payload}} when is_map(payload) -> {:ok, payload}
      {:ok, _missing_or_invalid} -> {:error, :resource_head_missing}
      {:error, _reason} -> {:error, :resource_head_read_failed}
    end
  end

  defp fetch_payload_map([], _tenant_id, _actor), do: %{}

  defp fetch_payload_map(document_ids, tenant_id, actor) do
    CanonicalVersion
    |> Ash.Query.filter(
      document_id in ^document_ids and latest == true and
        document_type in ["bill_payment", "finance.bill_payment"]
    )
    |> Ash.read!(actor: actor, tenant: tenant_id)
    |> Map.new(fn version -> {version.document_id, version.payload || %{}} end)
  end
end
