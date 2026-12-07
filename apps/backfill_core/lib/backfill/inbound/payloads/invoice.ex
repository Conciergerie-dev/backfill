# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.Invoice do
  @moduledoc """
  Validates incoming invoice payloads before they are transformed into canonical documents.
  """
  use Ecto.Schema

  use Backfill.Inbound.Payloads.Base,
    cast: [
      :invoice_id,
      :currency,
      :total_amount,
      :customer_id,
      :customer_name,
      :status,
      :approval_status,
      :payment_status,
      :amount_paid,
      :balance_due,
      :document_date,
      :effective_date,
      :issued_at,
      :due_at,
      :terms,
      :memo,
      :ship_method,
      :tax_behavior,
      :discount_details,
      :shipping_details,
      :billing_address,
      :shipping_address,
      :document_number,
      :lines,
      :dimensions,
      :metadata,
      :source_system,
      :connection_id,
      :subsidiary_id,
      :source_id
    ],
    required: [:invoice_id, :currency, :total_amount, :lines],
    default_source_from: :invoice_id

  @optional_line_decimal_fields ~w(quantity unit_amount unit_price discount_amount tax_amount taxable_amount tax_rate)
  @line_tax_statuses ~w(taxable exempt zero_rated reverse_charge not_applicable)

  @primary_key false
  embedded_schema do
    field(:invoice_id, :string)
    field(:currency, :string)
    field(:total_amount, :decimal)
    field(:customer_id, :string)
    field(:customer_name, :string)
    field(:status, :string)
    field(:approval_status, :string)
    field(:payment_status, :string)
    field(:amount_paid, :decimal)
    field(:balance_due, :decimal)
    field(:document_date, :date)
    field(:effective_date, :date)
    field(:issued_at, :utc_datetime)
    field(:due_at, :utc_datetime)
    field(:terms, :string)
    field(:memo, :string)
    field(:ship_method, :string)
    field(:tax_behavior, :string)
    field(:discount_details, {:array, :map}, default: [])
    field(:shipping_details, :map, default: %{})
    field(:billing_address, :map)
    field(:shipping_address, :map)
    field(:document_number, :string)
    field(:source_system, :string)
    field(:connection_id, :string)
    field(:subsidiary_id, :string)
    field(:source_id, :string)
    field(:metadata, :map, default: %{})
    field(:dimensions, :map, default: %{})
    field(:lines, {:array, :map})
  end

  # Accept nested payload (webhook style: {"payload": {...}})
  def validate(%{"payload" => payload} = params) when is_map(payload) do
    payload =
      payload
      |> Map.put("source_system", Map.get(params, "source_system", "api"))
      |> normalize_due_at()

    %__MODULE__{}
    |> changeset(payload)
    |> apply_validation()
  end

  # Accept direct invoice object ({"invoice": {...}})
  def validate(%{"invoice" => _} = params) do
    params
    |> Map.put("payload", params["invoice"])
    |> validate()
  end

  # Accept direct object with invoice fields ({"source_id": "...", "currency": "...", ...})
  # This is the preferred API format - no wrapping needed
  def validate(params) when is_map(params) do
    # Check if it looks like invoice data (has invoice_id/source_id or currency)
    if Map.has_key?(params, "invoice_id") or Map.has_key?(params, "source_id") or
         Map.has_key?(params, "currency") do
      params
      |> Map.put("source_system", Map.get(params, "source_system", "api"))
      |> normalize_due_at()
      |> super()
    else
      {:error,
       {:invalid_payload, %{payload: ["is required - must include source_id or currency"]}}}
    end
  end

  def validate(_), do: {:error, {:invalid_payload, %{payload: ["must be a valid map"]}}}

  # Canonical invoice heads store due dates without a time component. Accept those
  # when a draft is replayed through submit/approve, preserving the calendar date.
  defp normalize_due_at(params) do
    case Map.get(params, "due_at") do
      %Date{} = date ->
        Map.put(params, "due_at", DateTime.new!(date, ~T[00:00:00], "Etc/UTC"))

      <<_::binary-size(10)>> = value ->
        case Date.from_iso8601(value) do
          {:ok, date} -> Map.put(params, "due_at", DateTime.new!(date, ~T[00:00:00], "Etc/UTC"))
          _ -> params
        end

      _ ->
        params
    end
  end

  defp validate_lines(changeset) do
    lines = get_field(changeset, :lines, [])

    if is_list(lines) and Enum.all?(lines, &line_valid?/1) do
      changeset
    else
      add_error(
        changeset,
        :lines,
        "must be a list of line items with amount, description, and valid tax fields"
      )
    end
  end

  defp line_valid?(%{"amount" => amount, "description" => desc} = line)
       when is_binary(desc) and desc != "" do
    decimal_value?(amount) and optional_line_decimal_fields_valid?(line) and
      line_tax_status_valid?(line)
  end

  defp line_valid?(_), do: false

  defp optional_line_decimal_fields_valid?(line) do
    Enum.all?(@optional_line_decimal_fields, fn field ->
      case Map.get(line, field) do
        nil -> true
        "" -> true
        value -> decimal_value?(value)
      end
    end)
  end

  defp decimal_value?(nil), do: false
  defp decimal_value?(""), do: false
  defp decimal_value?(value), do: Decimal.cast(value) != :error

  defp line_tax_status_valid?(line) do
    case Map.get(line, "tax_status") do
      nil -> true
      "" -> true
      status -> status in @line_tax_statuses
    end
  end

  @doc false
  def after_base_changeset(changeset), do: validate_lines(changeset)
end
