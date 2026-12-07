# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.VendorCredits.Params do
  @moduledoc false

  import Backfill.MapUtils, only: [maybe_put: 3]

  alias Backfill.Contracts.Surface.VendorCredit, as: Contract
  alias BackfillWeb.Api.ControllerHelpers, as: H

  @protected_update_fields ~w(
    status approval_status application_status amount_applied amount_remaining
    submitted_at approved_at approved_by rejected_at voided_at
  )

  def normalize_create_attrs(params, _tenant_id, source_system) do
    params
    |> maybe_put_new("credit_id", params["source_id"])
    |> Map.put("source_system", source_system)
    |> Map.put_new("currency", "USD")
    |> Map.put_new("credit_id", Ash.UUID.generate())
    |> Contract.validate()
    |> case do
      {:ok, validated} ->
        {:ok, to_workflow_payload(validated)}

      {:error, errors} ->
        {:error, errors}
    end
  end

  def normalize_update_payload(record, latest_payload, params) do
    latest_payload
    |> H.put_payload_identity(record, "credit_id")
    |> H.put_payload_default("currency", record.currency)
    |> H.put_payload_default("total_amount", record.total_amount || Decimal.new("0"))
    |> H.put_payload_default("status", record.approval_status || :draft)
    |> H.put_payload_default("document_number", record.document_number)
    |> H.put_payload_default("vendor_id", record.vendor_id)
    |> H.put_payload_default("credit_date", record.credit_date || record.document_date)
    |> H.put_payload_default("document_date", record.document_date || record.credit_date)
    |> H.put_payload_default("effective_date", record.effective_date || record.document_date)
    |> H.merge_string_attrs(normalize_update_attrs(params))
  end

  def validate_update_params(params) do
    if Enum.any?(@protected_update_fields, &Map.has_key?(params, &1)) do
      {:error,
       {:invalid_payload,
        %{
          status:
            "Lifecycle and application balance fields must use their dedicated authenticated workflows"
        }}}
    else
      :ok
    end
  end

  def normalize_update_attrs(params) do
    document_date = params["document_date"] || params["credit_date"]

    %{}
    |> maybe_put(:metadata, params["metadata"])
    |> maybe_put(:document_number, params["document_number"])
    |> maybe_put(:subsidiary_id, params["subsidiary_id"])
    |> maybe_put(:description, params["description"])
    |> maybe_put(:vendor_id, params["vendor_id"])
    |> maybe_put(:vendor_name, params["vendor_name"])
    |> maybe_put(:currency, params["currency"])
    |> maybe_put(:total_amount, params["total_amount"])
    |> maybe_put(:subtotal, params["subtotal"])
    |> maybe_put(:tax_amount, params["tax_amount"])
    |> maybe_put(:discount_amount, params["discount_amount"])
    |> maybe_put(:document_date, document_date)
    |> maybe_put(:effective_date, params["effective_date"] || document_date)
    |> maybe_put(:credit_date, params["credit_date"])
    |> maybe_put(:billing_address, params["billing_address"])
    |> maybe_put(:shipping_address, params["shipping_address"])
    |> maybe_put(:billing_state, params["billing_state"])
    |> maybe_put(:billing_country_code, params["billing_country_code"])
  end

  defp to_workflow_payload(validated) do
    document_date = validated["document_date"] || validated["credit_date"]

    %{
      "credit_id" => validated["credit_id"],
      "source_id" => validated["credit_id"],
      "source_system" => validated["source_system"],
      "document_number" => blank_to_nil(validated["document_number"]),
      "vendor_id" => blank_to_nil(validated["vendor_id"]),
      "vendor_name" => blank_to_nil(validated["vendor_name"]),
      "status" => "draft",
      "approval_status" => "draft",
      "currency" => validated["currency"],
      "total_amount" => stringify_value(validated["total_amount"]),
      "document_date" => stringify_value(document_date),
      "effective_date" => stringify_value(validated["effective_date"] || document_date),
      "credit_date" => stringify_value(validated["credit_date"]),
      "description" => blank_to_nil(validated["description"]),
      "lines" => validated["lines"] || [],
      "metadata" => validated["metadata"] || %{}
    }
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.new()
  end

  defp maybe_put_new(map, _key, nil), do: map
  defp maybe_put_new(map, key, value), do: Map.put_new(map, key, value)

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp stringify_value(nil), do: nil
  defp stringify_value(%Decimal{} = decimal), do: Decimal.to_string(decimal)
  defp stringify_value(%Date{} = date), do: Date.to_iso8601(date)
  defp stringify_value(%DateTime{} = datetime), do: DateTime.to_iso8601(datetime)
  defp stringify_value(value), do: value
end
