# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.SalesOrders.Params do
  @moduledoc false

  import Backfill.MapUtils, only: [maybe_put: 3]

  alias Backfill.Contracts.Surface.SalesOrder, as: Contract

  @statuses %{
    "draft" => :draft,
    "open" => :open,
    "closed" => :closed,
    "void" => :void
  }

  @approval_statuses %{
    "draft" => :draft,
    "pending_approval" => :pending_approval,
    "approved" => :approved,
    "rejected" => :rejected,
    "void" => :void
  }

  def normalize_create_attrs(params, tenant_id, source_system) do
    params
    |> maybe_put_new("sales_order_id", params["source_id"])
    |> Map.put("source_system", source_system)
    |> Map.put_new("currency", "USD")
    |> Map.put_new("status", "draft")
    |> Map.put_new("sales_order_id", Ash.UUID.generate())
    |> Contract.validate()
    |> case do
      {:ok, validated} ->
        {:ok, to_resource_attrs(validated, tenant_id)}

      {:error, errors} ->
        {:error, errors}
    end
  end

  def normalize_update_attrs(params) do
    %{}
    |> maybe_put(:document_number, params["document_number"])
    |> maybe_put(:subsidiary_id, params["subsidiary_id"])
    |> maybe_put(:customer_id, params["customer_id"])
    |> maybe_put(:status, params["status"])
    |> maybe_put(:approval_status, params["approval_status"])
    |> maybe_put(:currency, params["currency"])
    |> maybe_put(:total_amount, params["total_amount"])
    |> maybe_put(:subtotal, params["subtotal"])
    |> maybe_put(:tax_amount, params["tax_amount"])
    |> maybe_put(:discount_amount, params["discount_amount"])
    |> maybe_put(:issued_at, params["issued_at"])
    |> maybe_put(:metadata, params["metadata"])
  end

  defp to_resource_attrs(validated, tenant_id) do
    approval_status =
      case validated["approval_status"] || validated["status"] do
        status when is_atom(status) -> status
        status when status in ["open", "closed"] -> :approved
        status -> Map.fetch!(@approval_statuses, status)
      end

    %{
      tenant_id: tenant_id,
      source_system: validated["source_system"],
      source_id: validated["sales_order_id"],
      document_number: blank_to_nil(validated["document_number"]),
      customer_id: blank_to_nil(validated["customer_id"]),
      status: status_atom(validated["status"]),
      approval_status: approval_status,
      currency: validated["currency"],
      total_amount: validated["total_amount"],
      issued_at: validated["issued_at"],
      metadata: validated["metadata"] || %{}
    }
  end

  defp maybe_put_new(map, _key, nil), do: map
  defp maybe_put_new(map, key, value), do: Map.put_new(map, key, value)

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp status_atom(status) when is_atom(status), do: status
  defp status_atom(status), do: Map.fetch!(@statuses, status)
end
