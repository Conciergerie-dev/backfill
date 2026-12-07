# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.BankTransfers.Params do
  @moduledoc false

  import Backfill.MapUtils, only: [maybe_put: 3]

  alias BackfillWeb.Api.ControllerHelpers, as: H

  def normalize_create_payload(params, source_system) do
    params
    |> maybe_put_new("transfer_id", params["source_id"])
    |> Map.put("source_system", source_system)
    |> Map.put_new("currency", "USD")
    |> Map.put_new("status", "draft")
    |> Map.put_new("transfer_id", Ash.UUID.generate())
  end

  def normalize_update_payload(record, latest_payload, params) do
    latest_payload
    |> H.put_payload_identity(record, "transfer_id")
    |> H.put_payload_default("amount", record.amount || Decimal.new("0"))
    |> H.put_payload_default("currency", record.currency)
    |> H.put_payload_default("destination_amount", record.destination_amount)
    |> H.put_payload_default("destination_currency", record.destination_currency)
    |> H.put_payload_default("exchange_rate", record.exchange_rate)
    |> H.put_payload_default("residual_account_id", record.residual_account_id)
    |> H.put_payload_default("residual_type", record.residual_type)
    |> H.put_payload_default("status", record.status || :draft)
    |> H.put_payload_default("transfer_date", record.transfer_date)
    |> H.put_payload_default("from_account_id", record.from_account_id)
    |> H.put_payload_default("to_account_id", record.to_account_id)
    |> H.merge_string_attrs(normalize_update_params(params))
  end

  def normalize_update_params(params) do
    %{}
    |> maybe_put(:transfer_number, params["transfer_number"])
    |> maybe_put(:amount, params["amount"])
    |> maybe_put(:currency, params["currency"])
    |> maybe_put(:destination_amount, params["destination_amount"])
    |> maybe_put(:destination_currency, params["destination_currency"])
    |> maybe_put(:exchange_rate, params["exchange_rate"])
    |> maybe_put(:residual_account_id, params["residual_account_id"])
    |> maybe_put(:residual_type, params["residual_type"])
    |> maybe_put(:transfer_date, params["transfer_date"])
    |> maybe_put(:memo, params["memo"])
    |> maybe_put(:from_account_id, params["from_account_id"])
    |> maybe_put(:to_account_id, params["to_account_id"])
    |> maybe_put(:metadata, params["metadata"])
  end

  defp maybe_put_new(map, _key, nil), do: map
  defp maybe_put_new(map, key, value), do: Map.put_new(map, key, value)
end
