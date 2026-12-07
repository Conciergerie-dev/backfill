# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.TransactionCalculator do
  @moduledoc "Computes native transaction subtotals and line taxes without executing provider code."

  alias Backfill.Domains.Platform, as: PlatformDomain
  alias Backfill.Money.Currency
  alias Backfill.Platform.CalculationSettings

  require Logger

  @subtract_types ~w(discount withholding)
  @add_types ~w(shipping tax fee duty rounding)
  @canonical_line_component_types ~w(discount shipping tax)

  @spec calculate(keyword()) :: {:ok, map()} | {:error, map()}
  def calculate(opts) do
    tenant_id = Keyword.fetch!(opts, :tenant_id)
    tenant = PlatformDomain.get_tenant!(tenant_id, tenant: tenant_id, authorize?: false)
    entity_type = Keyword.get(opts, :entity_type, "Invoice")
    mode = normalize_mode(Keyword.get(opts, :mode, :preview))
    operation = Keyword.get(opts, :operation, "create")
    draft = opts |> Keyword.get(:draft, %{}) |> stringify_keys()
    previous = opts |> Keyword.get(:previous, %{}) |> stringify_keys()
    settings = CalculationSettings.get(tenant)

    draft =
      if Map.get(draft, "currency") in [nil, ""],
        do: Map.put(draft, "currency", tenant.functional_currency),
        else: draft

    retired_provider? =
      settings["providers"] != %{} or
        retired_calculation?(draft) or retired_calculation?(previous)

    errors =
      if retired_provider? do
        [
          %{
            "code" => "retired_calculation_provider",
            "message" =>
              "This document uses a retired calculation provider. Review its saved tax and shipping amounts before editing."
          }
        ]
      else
        []
      end

    calculation =
      draft
      |> strip_calculation_owned_lines()
      |> initial_state()
      |> Map.put("draftHash", draft_hash(entity_type, operation, draft))
      |> Map.put("mode", Atom.to_string(mode))
      |> Map.put("errors", errors)

    calculation =
      Map.put(calculation, "enrichmentEnabled", calculation["acceptedComponents"] != [])

    if mode == :save and errors != [], do: {:error, calculation}, else: {:ok, calculation}
  end

  defp retired_calculation?(nil), do: false

  defp retired_calculation?(document) do
    components = get_in(document, ["metadata", "calculation", "accepted_components"]) || []

    Enum.any?(components, &(Map.get(&1, "namespace") not in [nil, "native"])) or
      Enum.any?(transaction_lines(document), fn line ->
        metadata = Map.get(line, "metadata", %{})

        Map.get(metadata, "calculation_owned") == true and
          Map.get(metadata, "namespace") not in [nil, "native"]
      end)
  end

  def draft_hash(entity_type, operation, draft, selections \\ %{}) do
    canonical = %{
      "entityType" => entity_type,
      "operation" => operation,
      "customerId" => Map.get(draft, "customer_id") || Map.get(draft, "customerId"),
      "billTo" => get_in(draft, ["addresses", "billTo"]) || Map.get(draft, "bill_to"),
      "shipTo" => get_in(draft, ["addresses", "shipTo"]) || Map.get(draft, "ship_to"),
      "currency" => Map.get(draft, "currency"),
      "documentDate" => Map.get(draft, "document_date") || Map.get(draft, "issued_at"),
      "terms" => Map.get(draft, "terms"),
      "selections" => selections,
      "lines" => Enum.map(transaction_lines(draft), &hash_line/1)
    }

    canonical
    |> canonicalize()
    |> Jason.encode!()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  def enrich_transaction_payload(_payload, %{"conflicts" => [_ | _]} = calculation),
    do: {:error, calculation}

  def enrich_transaction_payload(_payload, %{"errors" => [_ | _]} = calculation),
    do: {:error, calculation}

  def enrich_transaction_payload(payload, %{"enrichmentEnabled" => false}) when is_map(payload),
    do: {:ok, payload}

  def enrich_transaction_payload(payload, calculation)
      when is_map(payload) and is_map(calculation) do
    accepted = Map.get(calculation, "acceptedComponents", [])

    calculation_lines =
      accepted
      |> Enum.filter(&(&1["type"] in @canonical_line_component_types))
      |> Enum.map(&component_to_line/1)

    totals = Map.get(calculation, "totals", %{})

    metadata = maybe_put_calculation_metadata(Map.get(payload, "metadata", %{}), calculation)

    lines_key =
      case Map.get(payload, "lines") do
        [_ | _] ->
          "lines"

        _empty_or_missing ->
          if Map.has_key?(payload, "line_items"), do: "line_items", else: "lines"
      end

    other_lines_key = if lines_key == "lines", do: "line_items", else: "lines"

    payload =
      payload
      |> Map.delete(other_lines_key)
      |> Map.put(
        lines_key,
        Enum.reject(Map.get(payload, lines_key, []), &calculation_component_line?/1) ++
          calculation_lines
      )
      |> Map.put("total_amount", Map.get(totals, "total", Map.get(payload, "total_amount")))
      |> Map.put("metadata", metadata)

    {:ok, payload}
  end

  def enrich_invoice_payload(payload, calculation),
    do: enrich_transaction_payload(payload, calculation)

  defp compute_totals(currency, subtotal, components) do
    subtotal_decimal = decimal!(subtotal)

    sums =
      Enum.reduce(components, %{}, fn component, acc ->
        type = component["type"]
        amount = decimal!(component["amount"])
        Map.update(acc, type, amount, &Decimal.add(&1, amount))
      end)

    total =
      @add_types
      |> Enum.reduce(subtotal_decimal, fn type, acc ->
        Decimal.add(acc, Map.get(sums, type, Decimal.new(0)))
      end)
      |> then(fn amount ->
        Enum.reduce(@subtract_types, amount, fn type, acc ->
          Decimal.sub(acc, Map.get(sums, type, Decimal.new(0)))
        end)
      end)
      |> round_currency(currency)

    %{
      "currency" => currency,
      "subtotal" => decimal_to_string(round_currency(subtotal_decimal, currency)),
      "discount" =>
        decimal_to_string(round_currency(Map.get(sums, "discount", Decimal.new(0)), currency)),
      "shipping" =>
        decimal_to_string(round_currency(Map.get(sums, "shipping", Decimal.new(0)), currency)),
      "tax" => decimal_to_string(round_currency(Map.get(sums, "tax", Decimal.new(0)), currency)),
      "fee" => decimal_to_string(round_currency(Map.get(sums, "fee", Decimal.new(0)), currency)),
      "duty" =>
        decimal_to_string(round_currency(Map.get(sums, "duty", Decimal.new(0)), currency)),
      "withholding" =>
        decimal_to_string(round_currency(Map.get(sums, "withholding", Decimal.new(0)), currency)),
      "rounding" =>
        decimal_to_string(round_currency(Map.get(sums, "rounding", Decimal.new(0)), currency)),
      "total" => decimal_to_string(total)
    }
  end

  defp initial_state(draft) do
    currency = Map.fetch!(draft, "currency")
    lines = transaction_lines(draft)
    subtotal = lines |> subtotal_from_lines() |> round_currency(currency)
    native_components = native_line_tax_components(lines, currency)

    %{
      "totals" => compute_totals(currency, decimal_to_string(subtotal), native_components),
      "acceptedComponents" => native_components,
      "rejectedComponents" => [],
      "conflicts" => [],
      "warnings" => [],
      "errors" => [],
      "shippingOptions" => [],
      "addresses" => Map.get(draft, "addresses", %{})
    }
  end

  defp native_line_tax_components(lines, currency) do
    total =
      Enum.reduce(lines, Decimal.new(0), fn line, acc ->
        Decimal.add(acc, native_line_tax_amount(line))
      end)

    if Decimal.eq?(total, 0) do
      []
    else
      [
        %{
          "namespace" => "native",
          "id" => "line_tax",
          "type" => "tax",
          "label" => "Line tax",
          "amount" => decimal_to_string(round_currency(total, currency)),
          "currency" => currency,
          "provider" => "native",
          "strategy" => "exclusive"
        }
      ]
    end
  end

  defp native_line_tax_amount(line) do
    status = Map.get(line, "tax_status") || Map.get(line, :tax_status)

    if status in ["exempt", "zero_rated", "reverse_charge", "not_applicable"] do
      Decimal.new(0)
    else
      case Map.get(line, "tax_amount") || Map.get(line, :tax_amount) do
        nil ->
          Decimal.new(0)

        "" ->
          Decimal.new(0)

        value ->
          case decimal_parse(value) do
            {:ok, decimal} -> decimal
            :error -> Decimal.new(0)
          end
      end
    end
  end

  defp decimal_parse(%Decimal{} = decimal), do: {:ok, decimal}

  defp decimal_parse(value) when is_integer(value), do: {:ok, Decimal.new(value)}

  defp decimal_parse(value) when is_float(value), do: {:ok, Decimal.from_float(value)}

  defp decimal_parse(value) when is_binary(value) do
    case Decimal.parse(value) do
      {decimal, _rest} -> {:ok, decimal}
      :error -> :error
    end
  end

  defp decimal_parse(_), do: :error

  defp subtotal_from_lines(lines) do
    Enum.reduce(lines, Decimal.new(0), fn line, acc ->
      if calculation_component_line?(line) or line_type(line) == "tax" do
        acc
      else
        Decimal.add(acc, line_amount(line))
      end
    end)
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity

  defp line_amount(line) do
    amount = Map.get(line, "amount")

    if decimal_string?(amount) do
      decimal!(amount)
    else
      quantity = line |> Map.get("quantity", "1") |> decimal_or_default("1")

      rate =
        line |> Map.get("rate", Map.get(line, "unit_price", "0")) |> decimal_or_default("0")

      discount =
        line
        |> Map.get("discount_amount", Map.get(line, "discount", "0"))
        |> decimal_or_default("0")

      quantity
      |> Decimal.mult(rate)
      |> Decimal.sub(discount)
    end
  end

  defp hash_line(line) do
    %{
      "lineRef" => Map.get(line, "line_ref") || Map.get(line, "lineRef"),
      "productId" => Map.get(line, "product_id") || Map.get(line, "item_id"),
      "description" => Map.get(line, "description"),
      "quantity" => normalize_decimalish(Map.get(line, "quantity")),
      "unitPrice" => normalize_decimalish(Map.get(line, "unit_price") || Map.get(line, "rate")),
      "amount" => normalize_decimalish(Map.get(line, "amount")),
      "discount" =>
        normalize_decimalish(Map.get(line, "discount_amount") || Map.get(line, "discount")),
      "taxCode" => Map.get(line, "tax_code"),
      "dimensions" => Map.get(line, "dimensions", %{})
    }
  end

  defp component_to_line(component) do
    %{
      "line_type" => component["type"],
      "line_ref" => component["id"] || component["key"],
      "description" => component["label"],
      "amount" => component["amount"],
      "metadata" =>
        component
        |> Map.drop(["amount", "label"])
        |> Map.put("calculation_owned", true)
    }
  end

  defp strip_calculation_owned_lines(draft) do
    Enum.reduce(["lines", "line_items"], draft, fn key, acc ->
      case Map.get(acc, key) do
        lines when is_list(lines) ->
          Map.put(acc, key, Enum.reject(lines, &calculation_component_line?/1))

        _other ->
          acc
      end
    end)
  end

  defp transaction_lines(draft) do
    case Map.get(draft, "lines") do
      [_ | _] = lines ->
        lines

      _empty_or_missing ->
        case Map.get(draft, "line_items") do
          lines when is_list(lines) -> lines
          _other -> []
        end
    end
  end

  defp calculation_component_line?(line) when is_map(line) do
    metadata = Map.get(line, "metadata") || Map.get(line, :metadata) || %{}

    Map.get(metadata, "calculation_owned") == true or
      Map.get(metadata, :calculation_owned) == true or
      (present_string?(Map.get(metadata, "namespace")) and
         present_string?(Map.get(metadata, "id")))
  end

  defp calculation_component_line?(_line), do: false

  defp line_type(line),
    do: Map.get(line, "line_type") || Map.get(line, "lineType") || "product"

  defp maybe_put_calculation_metadata(metadata, calculation) do
    if persisted_calculation?(calculation) do
      Map.put(metadata, "calculation", persisted_metadata(calculation))
    else
      metadata
    end
  end

  defp persisted_calculation?(calculation) do
    Enum.any?(~w(acceptedComponents rejectedComponents conflicts warnings errors), fn key ->
      Map.get(calculation, key, []) != []
    end)
  end

  defp persisted_metadata(calculation) do
    %{
      "draft_hash" => calculation["draftHash"],
      "totals" => calculation["totals"],
      "accepted_components" => calculation["acceptedComponents"],
      "rejected_components" => calculation["rejectedComponents"],
      "conflicts" => calculation["conflicts"],
      "warnings" => calculation["warnings"]
    }
  end

  defp present_string?(value), do: is_binary(value) and String.trim(value) != ""

  defp normalize_mode("preview"), do: :preview

  defp normalize_mode(:preview), do: :preview

  defp normalize_mode("save"), do: :save

  defp normalize_mode(:save), do: :save

  defp normalize_mode(mode) do
    Logger.warning("Unknown calculation mode #{inspect(mode)}, falling back to preview")
    :preview
  end

  defp decimal_string?(value) when is_binary(value) do
    match?({_decimal, ""}, safe_decimal_parse(value))
  end

  defp decimal_string?(_), do: false

  defp decimal!(value) when is_binary(value) do
    case safe_decimal_parse(value) do
      {decimal, ""} -> decimal
      _ -> Decimal.new(0)
    end
  end

  defp decimal!(%Decimal{} = decimal), do: decimal

  defp decimal!(_value), do: Decimal.new(0)

  defp decimal_or_default(value, default) do
    if decimal_string?(value), do: decimal!(value), else: decimal!(default)
  end

  defp normalize_decimalish(value) when is_binary(value) do
    if decimal_string?(value), do: normalize_decimal_string(value), else: value
  end

  defp normalize_decimalish(value), do: value

  defp normalize_decimal_string(value) do
    value
    |> decimal!()
    |> Decimal.normalize()
    |> Decimal.to_string(:normal)
  end

  defp round_currency(decimal, currency) do
    Currency.round!(decimal, currency)
  end

  defp decimal_to_string(%Decimal{} = decimal) do
    Decimal.to_string(decimal, :normal)
  end

  # Decimal 2.3 raises ArgumentError on strings like "-", "+", or "." where the
  # sign/dot prefix has no digits behind it. Guard so callers can treat those as
  # non-decimal strings instead of crashing canonicalization.

  defp safe_decimal_parse(value) do
    Decimal.parse(value)
  rescue
    ArgumentError -> :error
  end

  defp canonicalize(%Decimal{} = value), do: decimal_to_string(value)

  defp canonicalize(value) when is_map(value) do
    value
    |> Enum.map(fn {key, val} -> {to_string(key), canonicalize(val)} end)
    |> Enum.sort_by(fn {key, _val} -> key end)
    |> Enum.map(fn {key, val} -> [key, val] end)
  end

  defp canonicalize(value) when is_list(value), do: Enum.map(value, &canonicalize/1)

  defp canonicalize(value) when is_binary(value), do: normalize_decimalish(value)

  defp canonicalize(value), do: value

  defp stringify_keys(nil), do: nil

  defp stringify_keys(%Decimal{} = value), do: value

  defp stringify_keys(%Date{} = value), do: Date.to_iso8601(value)

  defp stringify_keys(%DateTime{} = value), do: DateTime.to_iso8601(value)

  defp stringify_keys(%NaiveDateTime{} = value), do: NaiveDateTime.to_iso8601(value)

  defp stringify_keys(%Time{} = value), do: Time.to_iso8601(value)

  defp stringify_keys(map) when is_map(map) and not is_struct(map) do
    Map.new(map, fn {key, value} -> {to_string(key), stringify_keys(value)} end)
  end

  defp stringify_keys(list) when is_list(list), do: Enum.map(list, &stringify_keys/1)

  defp stringify_keys(value), do: value
end
