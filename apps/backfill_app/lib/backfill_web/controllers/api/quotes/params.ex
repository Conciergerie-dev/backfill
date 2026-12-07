# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Quotes.Params do
  @moduledoc false

  import Backfill.MapUtils, only: [maybe_put: 3]

  alias Backfill.Contracts.Surface.Quote, as: Contract
  alias BackfillWeb.Api.ControllerHelpers, as: H

  @statuses %{
    "draft" => :draft,
    "open" => :open,
    "accepted" => :accepted,
    "expired" => :expired,
    "void" => :void
  }

  def normalize_create_attrs(params, tenant_id, source_system) do
    params
    |> maybe_put_new("quote_id", params["source_id"])
    |> Map.put("source_system", source_system)
    |> Map.put_new("currency", "USD")
    |> Map.put_new("status", "draft")
    |> Map.put_new("quote_id", Ash.UUID.generate())
    |> Contract.validate()
    |> case do
      {:ok, validated} ->
        {:ok, to_resource_attrs(validated, tenant_id)}

      {:error, errors} ->
        {:error, errors}
    end
  end

  def normalize_update_payload(record, latest_payload, params) do
    latest_payload
    |> H.put_payload_identity(record, "quote_id")
    |> H.put_payload_default("currency", record.currency)
    |> H.put_payload_default("total_amount", record.total_amount || Decimal.new("0"))
    |> H.put_payload_default("status", record.status || :draft)
    |> H.put_payload_default("approval_status", record.approval_status || :draft)
    |> H.put_payload_default("document_number", record.document_number)
    |> H.put_payload_default("customer_id", record.customer_id)
    |> H.put_payload_default("issued_at", record.issued_at)
    |> H.put_payload_default("expires_at", record.expires_at)
    |> H.merge_string_attrs(normalize_update_attrs(params))
  end

  def normalize_update_attrs(params) do
    %{}
    |> maybe_put(:document_number, params["document_number"])
    |> maybe_put(:subsidiary_id, params["subsidiary_id"])
    |> maybe_put(:description, params["description"])
    |> maybe_put(:customer_id, params["customer_id"])
    |> maybe_put(:customer_name, params["customer_name"])
    |> maybe_put(:currency, params["currency"])
    |> maybe_put(:total_amount, params["total_amount"])
    |> maybe_put(:subtotal, params["subtotal"])
    |> maybe_put(:tax_amount, params["tax_amount"])
    |> maybe_put(:discount_amount, params["discount_amount"])
    |> maybe_put(:issued_at, params["issued_at"])
    |> maybe_put(:expires_at, params["expires_at"])
    |> maybe_put(:metadata, params["metadata"])
    |> maybe_put(:billing_address, params["billing_address"])
    |> maybe_put(:shipping_address, params["shipping_address"])
    |> maybe_put(:billing_state, params["billing_state"])
    |> maybe_put(:billing_country_code, params["billing_country_code"])
  end

  defp to_resource_attrs(validated, tenant_id) do
    %{
      tenant_id: tenant_id,
      source_system: validated["source_system"],
      source_id: validated["quote_id"],
      document_number: blank_to_nil(validated["document_number"]),
      customer_id: blank_to_nil(validated["customer_id"]),
      customer_name: blank_to_nil(validated["customer_name"]),
      status: status_atom(validated["status"]),
      currency: validated["currency"],
      total_amount: validated["total_amount"],
      issued_at: validated["issued_at"],
      expires_at: validated["expires_at"],
      description: blank_to_nil(validated["description"]),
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
