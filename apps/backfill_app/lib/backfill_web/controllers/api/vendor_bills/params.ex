# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.VendorBills.Params do
  @moduledoc false

  import Backfill.MapUtils, only: [maybe_put: 3]

  alias BackfillWeb.Api.ControllerHelpers, as: H

  @protected_update_fields ~w(
    status approval_status payment_status amount_paid amount_remaining paid_date
  )

  def normalize_create_payload(params, source_system) do
    params
    |> Map.put("source_system", source_system)
    |> Map.put_new("bill_id", Ash.UUID.generate())
  end

  def normalize_update_payload(record, latest_payload, params) do
    latest_payload
    |> H.put_payload_identity(record, "bill_id")
    |> H.put_payload_default("vendor_id", record.vendor_id)
    |> H.put_payload_default("currency", record.currency)
    |> H.put_payload_default("total_amount", record.total_amount || Decimal.new("0"))
    |> H.put_payload_default("document_number", record.document_number)
    |> H.put_payload_default("document_date", record.document_date || record.bill_date)
    |> H.put_payload_default("effective_date", record.effective_date || record.document_date)
    |> H.put_payload_default("bill_date", record.bill_date || record.document_date)
    |> H.put_payload_default("due_date", record.due_date)
    |> H.put_payload_default("lines", [])
    |> H.merge_string_attrs(normalize_update_params(params))
  end

  def normalize_retry_payload(record, accepted_payload, params) do
    accepted_payload
    |> H.put_payload_identity(record, "bill_id")
    |> H.merge_string_attrs(normalize_update_params(params))
  end

  def validate_update_params(params) do
    if Enum.any?(@protected_update_fields, &Map.has_key?(params, &1)) do
      {:error,
       {:invalid_payload,
        %{
          status:
            "Lifecycle and payment balance fields must use their dedicated authenticated workflows"
        }}}
    else
      :ok
    end
  end

  def normalize_update_params(params) do
    document_date = params["document_date"] || params["bill_date"]
    effective_date = params["effective_date"] || document_date

    %{}
    |> maybe_put(:document_number, params["document_number"])
    |> maybe_put(:vendor_id, params["vendor_id"])
    |> maybe_put(:currency, params["currency"])
    |> maybe_put(:total_amount, params["total_amount"])
    |> maybe_put(:document_date, document_date)
    |> maybe_put(:effective_date, effective_date)
    |> maybe_put(:bill_date, params["bill_date"])
    |> maybe_put(:due_date, params["due_date"])
    |> maybe_put(:metadata, params["metadata"])
  end
end
