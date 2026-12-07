# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Tracing do
  @moduledoc """
  Service module for tracing documents through the pipeline.
  """

  require Ash.Query
  alias Ash.Query
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.{Customer, Invoice, Item, Payment, VendorBill}
  alias Backfill.Resources.Tenant
  alias Backfill.TenantContext

  @searchable_resources [Invoice, Customer, Payment, VendorBill, Item]

  @doc """
  Searches for documents with the given source ID across all tenants.
  Queries each searchable resource once per tenant and returns matches with metadata.
  """
  def search(source_id) do
    {:ok, tenants} = Ash.read(Tenant)

    Enum.flat_map(tenants, fn tenant ->
      search_tenant(tenant, source_id)
    end)
  end

  defp search_tenant(tenant, source_id) do
    Enum.flat_map(@searchable_resources, fn resource ->
      case fetch_document(resource, tenant.id, source_id) do
        nil -> []
        doc -> [enrich_result(doc, tenant, resource)]
      end
    end)
  end

  defp fetch_document(resource, tenant_id, source_id) do
    resource
    |> Query.filter(source_id == ^source_id)
    |> TenantContext.attach(tenant_id)
    |> Ash.read_one()
    |> case do
      {:ok, doc} -> doc
      _ -> nil
    end
  end

  defp enrich_result(doc, tenant, resource) do
    %{
      id: doc.id,
      source_id: doc.source_id,
      display_id: get_display_id(doc),
      type: resource_name(resource),
      resource_module: resource,
      tenant: tenant,
      status: Map.get(doc, :status),
      created_at: Map.get(doc, :inserted_at)
    }
  end

  defp resource_name(Invoice), do: "Invoice"
  defp resource_name(Customer), do: "Customer"
  defp resource_name(Payment), do: "Payment"
  defp resource_name(VendorBill), do: "Vendor Bill"
  defp resource_name(Item), do: "Item"
  defp resource_name(_), do: "Document"

  defp get_display_id(%{document_number: num}) when not is_nil(num), do: num
  defp get_display_id(%{name: name}) when not is_nil(name), do: name
  defp get_display_id(doc), do: doc.source_id

  @doc """
  Loads the full trace for a specific document (by internal ID and Tenant ID).
  """
  def trace(tenant_id, resource_module, document_id) do
    # 1. Load Document
    document = Ash.get!(resource_module, document_id, tenant: tenant_id)

    # 2. Load Versions
    versions =
      CanonicalVersion
      |> Query.filter(document_id == ^document_id)
      |> Query.sort(inserted_at: :desc)
      # Preload connected JE
      |> Query.load(:journal_entry)
      |> TenantContext.attach(tenant_id)
      |> Ash.read!()

    %{
      document: document,
      versions: versions
    }
  end
end
