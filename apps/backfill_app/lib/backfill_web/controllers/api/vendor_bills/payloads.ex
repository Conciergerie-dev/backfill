# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.VendorBills.Payloads do
  @moduledoc false

  require Ash.Query

  alias Backfill.Domains.Document
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.Vendor

  def fetch_latest_payloads([], _tenant_id, _actor), do: %{}

  def fetch_latest_payloads(vendor_bills, tenant_id, actor) do
    payloads =
      vendor_bills
      |> Enum.map(& &1.id)
      |> fetch_payload_map(tenant_id, actor)

    names = vendor_names(vendor_bills, tenant_id, actor)

    Map.new(vendor_bills, fn bill ->
      {bill.id, put_vendor_name(Map.get(payloads, bill.id, %{}), bill, names)}
    end)
  end

  def fetch_latest_payload(vendor_bill, tenant_id, actor) do
    payload =
      case Document.get_latest_document_version(vendor_bill.id, actor: actor, tenant: tenant_id) do
        {:ok, nil} -> %{}
        {:ok, version} -> version.payload || %{}
        {:error, _} -> %{}
      end

    put_vendor_name(payload, vendor_bill, vendor_names([vendor_bill], tenant_id, actor))
  end

  defp put_vendor_name(payload, bill, names) do
    case Map.get(names, bill.vendor_id) do
      nil -> payload
      name -> Map.put(payload, "vendor_name", name)
    end
  end

  # Imported bills may carry a foreign vendor_id: only UUIDs can name a vendor row.
  defp vendor_names(vendor_bills, tenant_id, actor) do
    ids =
      vendor_bills
      |> Enum.map(& &1.vendor_id)
      |> Enum.filter(&(is_binary(&1) and match?({:ok, _}, Ecto.UUID.cast(&1))))
      |> Enum.uniq()

    if ids == [] do
      %{}
    else
      Vendor
      |> Ash.Query.filter(id in ^ids)
      |> Ash.read!(actor: actor, tenant: tenant_id)
      |> Map.new(&{&1.id, &1.name})
    end
  end

  defp fetch_payload_map([], _tenant_id, _actor), do: %{}

  defp fetch_payload_map(document_ids, tenant_id, actor) do
    CanonicalVersion
    |> Ash.Query.filter(document_id in ^document_ids and latest == true)
    |> Ash.read!(actor: actor, tenant: tenant_id)
    |> Map.new(fn version -> {version.document_id, version.payload || %{}} end)
  end
end
