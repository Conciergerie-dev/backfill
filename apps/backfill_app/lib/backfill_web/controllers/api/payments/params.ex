# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Payments.Params do
  @moduledoc false

  alias Backfill.Provenance.PaymentCommandIdentity
  alias BackfillWeb.Api.ControllerHelpers, as: H

  @canonical_business_fields ~w(
    connection_id subsidiary_id customer_id invoice_id payment_method payment_method_type
    payment_method_details reference_number memo deposit_to_account_id deposit_to_account_code
    deposit_account_id fees balance_transaction_id fee_amount net_amount tax_amount fee_details
    settlement_payout_id source_currency settlement_currency exchange_rate occurred_at settled_at
    allocations dimensions source_metadata metadata
  )

  def put_command_identity(params, command_key) do
    if Map.get(params, "payment_id") in [nil, ""] do
      Map.put(params, "payment_id", PaymentCommandIdentity.generated_source_id(command_key))
    else
      params
    end
  end

  def normalize_canonical_payload(%{canonical: canonical}, params) do
    params
    |> Map.take(@canonical_business_fields)
    |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
    |> Map.new()
    |> then(&Map.merge(canonical, &1))
  end

  def normalize_update_payload(payment, latest_payload, params) do
    latest_payload
    |> H.put_payload_identity(payment, "payment_id")
    |> H.put_payload_default("connection_id", payment.connection_id)
    |> H.put_payload_default("amount", payment.amount || Decimal.new("0"))
    |> H.put_payload_default("currency", payment.currency)
    |> H.put_payload_default("status", payment.status || :pending)
    |> H.put_payload_default("customer_id", payment.customer_id)
    |> H.put_payload_default("invoice_id", payment.invoice_id)
    |> H.put_payload_default("payment_method", payment.payment_method)
    |> H.put_payload_default("payment_method_type", payment.payment_method_type)
    |> H.put_payload_default("deposit_to_account_id", payment.deposit_account_id)
    |> H.put_payload_default("occurred_at", payment.occurred_at)
    |> H.merge_string_attrs(params)
  end
end
