# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.Expense do
  @moduledoc """
  Validates incoming expense payloads before they are transformed into canonical documents.
  """
  use Ecto.Schema

  use Backfill.Inbound.Payloads.Base,
    cast: [
      :expense_id,
      :amount,
      :currency,
      :tax_amount,
      :approval_status,
      :document_date,
      :effective_date,
      :expense_date,
      :status,
      :transaction_type,
      :category,
      :description,
      :memo,
      :expense_account_id,
      :expense_account_code,
      :vendor_id,
      :vendor_name,
      :is_1099_eligible,
      :form_1099_type,
      :payment_method,
      :payment_method_type,
      :payment_method_details,
      :payment_account_id,
      :line_items,
      :lines,
      :dimensions,
      :metadata,
      :source_system,
      :connection_id,
      :subsidiary_id,
      :source_id
    ],
    required: [:expense_id, :amount],
    default_source_from: :expense_id

  @primary_key false
  embedded_schema do
    field(:expense_id, :string)
    field(:amount, :decimal)
    field(:currency, :string)
    field(:tax_amount, :decimal)
    field(:approval_status, :string)
    field(:document_date, :date)
    field(:effective_date, :date)
    field(:expense_date, :date)
    field(:status, :string)
    field(:transaction_type, :string)
    field(:category, :string)
    field(:description, :string)
    field(:memo, :string)
    field(:expense_account_id, :string)
    field(:expense_account_code, :string)
    field(:vendor_id, :string)
    field(:vendor_name, :string)
    field(:is_1099_eligible, :boolean, default: false)
    field(:form_1099_type, :string)
    field(:payment_method, :string)
    field(:payment_method_type, :string)
    field(:payment_method_details, :map, default: %{})
    field(:payment_account_id, :string)
    field(:line_items, {:array, :map}, default: [])
    field(:lines, {:array, :map}, default: [])
    field(:source_system, :string)
    field(:connection_id, :string)
    field(:subsidiary_id, :string)
    field(:source_id, :string)
    field(:metadata, :map, default: %{})
    field(:dimensions, :map, default: %{})
  end

  # Accept nested payload (webhook style: {"payload": {...}})
  def validate(%{"payload" => payload} = params) when is_map(payload) do
    payload =
      payload
      |> Map.put("source_system", Map.get(params, "source_system", "api"))

    %__MODULE__{}
    |> changeset(payload)
    |> apply_validation()
  end

  # Accept direct expense object ({"expense": {...}})
  def validate(%{"expense" => _} = params) do
    params
    |> Map.put("payload", params["expense"])
    |> validate()
  end

  # Accept direct object with expense fields
  def validate(params) when is_map(params) do
    if Map.has_key?(params, "expense_id") or Map.has_key?(params, "source_id") or
         Map.has_key?(params, "amount") do
      params
      |> Map.put("source_system", Map.get(params, "source_system", "api"))
      |> super()
    else
      {:error,
       {:invalid_payload, %{payload: ["is required - must include expense_id or amount"]}}}
    end
  end

  def validate(_), do: {:error, {:invalid_payload, %{payload: ["must be a valid map"]}}}
end
