# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.Payment do
  @moduledoc """
  Validates incoming payment payloads.

  This validator accepts the legacy ingress alias `deposit_account_id` and maps
  it into canonical `deposit_to_account_id` later in `Backfill.Canonical.Payment`.
  Generated canonical schemas intentionally expose only the canonical field name.
  """
  use Ecto.Schema

  @statuses ~w(pending completed failed refunded void)

  use Backfill.Inbound.Payloads.Base,
    cast: [
      :id,
      :payment_id,
      :source_id,
      :connection_id,
      :source_system,
      :subsidiary_id,
      :amount,
      :currency,
      :status,
      :customer_id,
      :invoice_id,
      :payment_method,
      :payment_method_type,
      :payment_method_details,
      :reference_number,
      :memo,
      :deposit_to_account_id,
      :deposit_to_account_code,
      :deposit_account_id,
      :fees,
      :balance_transaction_id,
      :fee_amount,
      :net_amount,
      :tax_amount,
      :fee_details,
      :settlement_payout_id,
      :source_currency,
      :settlement_currency,
      :exchange_rate,
      :occurred_at,
      :settled_at,
      :allocations,
      :dimensions,
      :source_metadata,
      :metadata
    ],
    required: [:payment_id, :connection_id, :amount, :currency, :status],
    default_source_from: :payment_id

  @primary_key false
  embedded_schema do
    field(:id, :string)
    field(:payment_id, :string)
    field(:source_id, :string)
    field(:connection_id, :string)
    field(:source_system, :string)
    field(:subsidiary_id, :string)
    field(:amount, :decimal)
    field(:currency, :string)
    field(:status, :string)
    field(:customer_id, :string)
    field(:invoice_id, :string)
    field(:payment_method, :string)
    field(:payment_method_type, :string)
    field(:payment_method_details, :map, default: %{})
    field(:reference_number, :string)
    field(:memo, :string)
    field(:deposit_to_account_id, :string)
    field(:deposit_to_account_code, :string)
    field(:deposit_account_id, :string)
    field(:fees, :decimal)
    field(:balance_transaction_id, :string)
    field(:fee_amount, :decimal)
    field(:net_amount, :decimal)
    field(:tax_amount, :decimal)
    field(:fee_details, {:array, :map}, default: [])
    field(:settlement_payout_id, :string)
    field(:source_currency, :string)
    field(:settlement_currency, :string)
    field(:exchange_rate, :decimal)
    field(:occurred_at, :utc_datetime)
    field(:settled_at, :utc_datetime)
    field(:allocations, {:array, :map}, default: [])
    field(:dimensions, :map, default: %{})
    field(:source_metadata, :map, default: %{})
    field(:metadata, :map, default: %{})
  end

  @doc false
  def after_base_changeset(changeset) do
    changeset
    |> validate_inclusion(:status, @statuses,
      message: "must be one of: #{Enum.join(@statuses, ", ")}"
    )
    |> validate_allocations()
  end

  defp validate_allocations(changeset) do
    case raw_allocations(changeset) do
      nil ->
        changeset

      allocations when is_list(allocations) ->
        if Enum.all?(allocations, &allocation_valid?/1) do
          changeset
        else
          add_error(
            changeset,
            :allocations,
            "must be a list of allocations with invoice_id and amount"
          )
        end

      _ ->
        add_error(
          changeset,
          :allocations,
          "must be a list of allocations with invoice_id and amount"
        )
    end
  end

  defp allocation_valid?(%{"invoice_id" => invoice_id, "amount" => amount})
       when is_binary(invoice_id) and invoice_id != "" do
    Decimal.cast(amount) != :error
  end

  defp allocation_valid?(%{invoice_id: invoice_id, amount: amount})
       when is_binary(invoice_id) and invoice_id != "" do
    Decimal.cast(amount) != :error
  end

  defp allocation_valid?(_), do: false

  defp raw_allocations(%Ecto.Changeset{params: params}) when is_map(params) do
    Map.get(params, "allocations") || Map.get(params, :allocations)
  end

  defp raw_allocations(_), do: nil
end
