# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Live.Canonical.DocumentFormTotals do
  @moduledoc """
  Thin wrapper around `TransactionCalculation` for workflow-backed document
  create/edit forms that do not have a dedicated Form module.

  Each calling LiveView supplies its own `entity_type` (e.g. `"Quote"`) and
  `build_draft/1` function. This module keeps the per-form wiring small:
  `assign_defaults/1`, `mark_stale/1`, and `handle_recalculate/3`.
  """

  alias Backfill.Addresses.CalculatorInput
  alias Backfill.Canonical.Document, as: CanonicalDocument
  alias BackfillWeb.Live.Canonical.TransactionCalculation

  @tax_fields ~w(tax_code taxable_amount tax_rate tax_amount tax_status tax_exempt_reason tax_details)
  @non_taxable_statuses ~w(exempt zero_rated reverse_charge not_applicable)

  @type build_draft :: (Phoenix.LiveView.Socket.t() -> map())

  defdelegate assign_defaults(socket), to: TransactionCalculation
  defdelegate mark_stale(socket), to: TransactionCalculation
  defdelegate reset(socket), to: TransactionCalculation
  defdelegate save_blocked?(assigns), to: TransactionCalculation

  @spec handle_recalculate(Phoenix.LiveView.Socket.t(), String.t(), build_draft()) ::
          {:noreply, Phoenix.LiveView.Socket.t()}
  def handle_recalculate(socket, entity_type, build_draft_fun) do
    TransactionCalculation.recalculate(socket, build_draft_fun, entity_type: entity_type)
  end

  def customer_draft(assigns, customer, customer_id, date_field) do
    params = assigns.form.params || %{}
    tenant_id = assigns.tenant && assigns.tenant.id

    %{
      "customer_id" => customer_id,
      "currency" => params["currency"],
      "document_date" => params[date_field],
      "customer" =>
        CalculatorInput.customer_snapshot(tenant_id, customer, addressable_type: "customer"),
      "addresses" => CalculatorInput.addresses(tenant_id, "customer", customer && customer.id),
      "lines" => Enum.map(assigns.line_items, &calculation_line/1)
    }
  end

  def vendor_draft(lines, vendor, vendor_id, currency, date) do
    %{
      "vendor_id" => vendor_id,
      "currency" => currency,
      "document_date" => date,
      "vendor" =>
        vendor &&
          %{
            "id" => vendor.id,
            "name" => vendor.name,
            "email" => Map.get(vendor, :email),
            "metadata" => Map.get(vendor, :metadata) || %{}
          },
      "lines" => Enum.map(lines, &calculation_line/1)
    }
  end

  @doc """
  Maps a line-item form into the native transaction calculation shape,
  preserving its quantity, amounts, tax details, and accounting dimensions.
  """
  @spec calculation_line(map()) :: map()
  def calculation_line(line) when is_map(line) do
    line = normalize_line_tax(line)

    %{
      "line_ref" => line["line_ref"] || line["id"],
      "line_type" => line["line_type"],
      "item_id" => line["item_id"],
      "description" => line["description"],
      "quantity" => line["quantity"] || "1",
      "rate" => line["rate"],
      "amount" => line["amount"],
      "discount_amount" => line["discount_amount"],
      "account_id" => line["account_id"],
      "expense_account_id" => line["expense_account_id"],
      "taxable" => Map.get(line, "taxable", true),
      "tax_code" => line["tax_code"],
      "taxable_amount" => line["taxable_amount"],
      "tax_rate" => line["tax_rate"],
      "tax_amount" => line["tax_amount"],
      "tax_status" => line["tax_status"],
      "tax_exempt_reason" => line["tax_exempt_reason"],
      "tax_details" => line["tax_details"],
      "dimensions" => Map.get(line, "dimensions", %{}),
      "metadata" => Map.get(line, "metadata", %{})
    }
  end

  def calculation_line(_line), do: %{}

  @doc """
  Normalizes line-level native tax summary fields for manual form editing.

  `tax_rate` uses the canonical decimal-fraction representation (`0.0825` for
  8.25%). Non-taxable statuses keep the tax basis for reporting but force
  `tax_amount` to zero.
  """
  @spec normalize_line_tax(map(), String.t() | nil) :: map()
  def normalize_line_tax(line, target_field \\ nil)

  # Fork: a VAT line is the tax itself, no tax applies on top of it.
  def normalize_line_tax(%{"line_type" => "tax"} = line, _target_field),
    do: Map.put(line, "tax_amount", line["amount"])

  def normalize_line_tax(line, target_field) when is_map(line) do
    if blank_business_line?(line) and not has_tax_input?(line) do
      line
    else
      status = normalize_tax_status(line["tax_status"])
      tax_details = CanonicalDocument.normalize_tax_details(line["tax_details"])
      taxable_amount = normalized_taxable_amount(line, target_field)
      tax_amount = normalized_tax_amount(line, target_field, status, taxable_amount, tax_details)

      line
      |> put_decimal_field("taxable_amount", taxable_amount)
      |> put_decimal_field("tax_amount", tax_amount)
      |> maybe_put_tax_status(status)
      |> normalize_tax_exempt_reason(status)
      |> sync_tax_details(tax_details, status, tax_amount)
    end
  end

  def normalize_line_tax(line, _target_field), do: line

  @spec normalize_line_taxes([map()], [String.t()] | nil) :: [map()]
  def normalize_line_taxes(lines, target) when is_list(lines) do
    Enum.with_index(lines, fn line, idx ->
      normalize_line_tax(line, targeted_line_field(target, idx))
    end)
  end

  def normalize_line_taxes(lines, _target), do: lines

  @doc "Returns the derived line tax amount as a Decimal."
  @spec line_tax_amount(map()) :: Decimal.t()
  def line_tax_amount(line) when is_map(line) do
    line
    |> normalize_line_tax()
    |> Map.get("tax_amount")
    |> parse_decimal()
  end

  def line_tax_amount(_line), do: Decimal.new(0)

  @doc "Returns the line taxable basis as a Decimal."
  @spec line_taxable_amount(map()) :: Decimal.t()
  def line_taxable_amount(line) when is_map(line) do
    line
    |> normalize_line_tax()
    |> Map.get("taxable_amount")
    |> parse_decimal()
  end

  def line_taxable_amount(_line), do: Decimal.new(0)

  defp normalized_taxable_amount(line, target_field) do
    basis = line_tax_basis(line)

    cond do
      target_field == "taxable_amount" and present?(line["taxable_amount"]) ->
        parse_decimal(line["taxable_amount"])

      target_field in ~w(quantity rate amount discount_amount) ->
        basis

      present?(line["taxable_amount"]) ->
        parse_decimal(line["taxable_amount"])

      true ->
        basis
    end
  end

  defp normalized_tax_amount(line, target_field, status, taxable_amount, tax_details) do
    cond do
      status in @non_taxable_statuses ->
        Decimal.new(0)

      target_field == "tax_amount" and present?(line["tax_amount"]) ->
        parse_decimal(line["tax_amount"])

      tax_details != [] ->
        Enum.reduce(tax_details, Decimal.new(0), fn detail, acc ->
          Decimal.add(acc, parse_decimal(detail["tax_amount"]))
        end)

      target_field in ~w(tax_rate taxable_amount quantity rate amount discount_amount tax_status) or
          not present?(line["tax_amount"]) ->
        Decimal.mult(taxable_amount, parse_decimal(line["tax_rate"]))

      true ->
        parse_decimal(line["tax_amount"])
    end
  end

  defp line_tax_basis(line) do
    amount = parse_decimal(line["amount"])

    if Decimal.eq?(amount, 0) do
      quantity = parse_decimal(line["quantity"], Decimal.new(1))
      rate = parse_decimal(line["rate"])
      discount = parse_decimal(line["discount_amount"])

      quantity
      |> Decimal.mult(rate)
      |> Decimal.sub(discount)
      |> max_decimal(Decimal.new(0))
    else
      amount
    end
  end

  defp targeted_line_field(["lines", index, field], idx) when is_binary(index) do
    if index == to_string(idx), do: field
  end

  defp targeted_line_field(_target, _idx), do: nil

  defp put_decimal_field(line, key, value) do
    Map.put(line, key, Decimal.to_string(value))
  end

  defp maybe_put_tax_status(line, ""), do: line
  defp maybe_put_tax_status(line, status), do: Map.put(line, "tax_status", status)

  defp normalize_tax_exempt_reason(line, status) when status in @non_taxable_statuses do
    line
  end

  defp normalize_tax_exempt_reason(line, _status) do
    Map.put(line, "tax_exempt_reason", "")
  end

  defp sync_tax_details(line, details, status, _tax_amount)
       when status in @non_taxable_statuses do
    case details do
      [] ->
        line

      _ ->
        Map.put(
          line,
          "tax_details",
          Enum.map(details, &Map.put(&1, "tax_amount", Decimal.new(0)))
        )
    end
  end

  defp sync_tax_details(line, [], _status, tax_amount) do
    if Decimal.gt?(tax_amount, Decimal.new(0)) do
      Map.put(line, "tax_details", [manual_tax_detail(line)])
    else
      line
    end
  end

  defp sync_tax_details(line, details, _status, _tax_amount) do
    Map.put(line, "tax_details", details)
  end

  defp normalize_tax_status(status) when status in @non_taxable_statuses, do: status
  defp normalize_tax_status("taxable"), do: "taxable"
  defp normalize_tax_status(_status), do: ""

  defp has_tax_input?(line) do
    Enum.any?(@tax_fields, fn field ->
      case line[field] do
        details when is_list(details) -> details != []
        value -> present?(value) and value != "0"
      end
    end)
  end

  defp manual_tax_detail(line) do
    tax_detail_ref =
      case line["line_ref"] || line["id"] do
        ref when is_binary(ref) and ref != "" -> "#{ref}_manual_tax"
        _ -> "manual_tax"
      end

    [
      %{
        "tax_detail_ref" => tax_detail_ref,
        "tax_name" => "Manual tax",
        "tax_code" => line["tax_code"],
        "rate" => line["tax_rate"],
        "taxable_amount" => line["taxable_amount"],
        "tax_amount" => line["tax_amount"],
        "amount_includes_tax" => line["amount_includes_tax"] == true,
        "taxability_reason" => line["tax_exempt_reason"],
        "metadata" => %{"source" => "manual_summary"}
      }
    ]
    |> CanonicalDocument.normalize_tax_details()
    |> List.first()
  end

  defp blank_business_line?(line) do
    Enum.all?(~w(item_id description rate amount discount_amount), &blank?(line[&1]))
  end

  defp parse_decimal(nil), do: Decimal.new(0)
  defp parse_decimal(""), do: Decimal.new(0)
  defp parse_decimal(%Decimal{} = decimal), do: decimal
  defp parse_decimal(value) when is_integer(value), do: Decimal.new(value)
  defp parse_decimal(value) when is_float(value), do: Decimal.from_float(value)

  defp parse_decimal(value) when is_binary(value) do
    case value |> String.replace(",", "") |> Decimal.parse() do
      {decimal, _rest} -> decimal
      :error -> Decimal.new(0)
    end
  end

  defp parse_decimal(_value), do: Decimal.new(0)

  defp parse_decimal(value, default) do
    decimal = parse_decimal(value)
    if Decimal.eq?(decimal, 0), do: default, else: decimal
  end

  defp blank?(nil), do: true
  defp blank?(""), do: true
  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(_value), do: false

  defp present?(value), do: not blank?(value)
  defp max_decimal(a, b), do: if(Decimal.gt?(a, b), do: a, else: b)
end
