# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Shared.LineNormalization do
  @moduledoc """
  Shared helpers for normalizing lines across all connectors.

  Ensures consistent output regardless of source system by providing
  standardized builders for canonical line types.

  ## Line Types

  | Type | Purpose |
  |------|---------|
  | `line_item` | Revenue/product lines |
  | `service` | Service-like revenue/cost lines, including provider fees |
  | `tax` | Tax amounts (can be per-line or document-level) |
  | `discount` | Discounts and coupons |
  | `shipping` | Shipping/freight costs |

  ## Tax Scenarios

  This module handles all 4 tax representation scenarios:

  1. **Per-line multiple taxes** (Stripe `taxes[]`/`tax_amounts[]`)
  2. **Per-line single tax** (`line.tax_amount`)
  3. **Explicit tax lines** (QuickBooks `TaxLineDetail`)
  4. **Document-level tax** (QuickBooks `TxnTaxDetail`)

  ## Usage

      alias Backfill.Connectors.Shared.LineNormalization

      # Build a tax line
      LineNormalization.build_tax_line(%{
        line_ref: "tax_1",
        amount: Decimal.new("8.00"),
        source_line_ref: "item_1",
        tax_behavior: "exclusive"
      })

      # Emit tax lines from a Stripe line item
      LineNormalization.emit_tax_lines(%{
        line_ref: "sli_123",
        taxes: line["taxes"],
        mapper: &map_stripe_tax/1
      })
  """

  alias Backfill.Canonical.Document, as: CanonicalDoc
  alias Backfill.Connectors.Shared.Currency

  # Valid line types
  @postable_sales_line_types ~w(line_item product service tax discount shipping)
  @postable_purchase_line_types ~w(line_item product service shipping tax)
  @non_posting_line_types ~w(subtotal description_only)
  @valid_line_types Enum.uniq(
                      @postable_sales_line_types ++
                        @postable_purchase_line_types ++ @non_posting_line_types
                    )
  @taxable_parent_line_types ~w(line_item product service shipping)

  @doc """
  Returns the list of valid line types.
  """
  def valid_line_types, do: @valid_line_types

  @doc """
  Returns line types that sales document policy packs must post.
  """
  def postable_sales_line_types, do: @postable_sales_line_types

  @doc """
  Returns line types that purchase document policy packs must post.
  """
  def postable_purchase_line_types, do: @postable_purchase_line_types

  @doc """
  Returns valid informational line types that policy packs intentionally do not post.
  """
  def non_posting_line_types, do: @non_posting_line_types

  @doc """
  Emit tax lines across all 4 tax representation scenarios.

  The `mapper` function extracts canonical fields from raw tax payloads.
  Everything else (line construction, source_line_ref wiring, defaults)
  is handled by this helper.

  ## Options

  - `:line_ref` - Parent line reference (for per-line taxes)
  - `:taxes` - List of tax objects or document-level tax map
  - `:single_tax_amount` - Single tax amount for simple cases
  - `:explicit_tax_lines` - Already-separate tax lines (pass through)
  - `:mapper` - Function to extract canonical fields from raw tax

  ## Examples

      # Per-line multiple taxes (Stripe)
      emit_tax_lines(%{
        line_ref: "sli_123",
        taxes: line["taxes"],
        mapper: &map_stripe_tax/1
      })

      # Document-level tax (QuickBooks)
      emit_tax_lines(%{
        taxes: invoice["TxnTaxDetail"],
        mapper: &map_qbo_tax/1
      })
  """
  def emit_tax_lines(opts) when is_map(opts) do
    cond do
      # Scenario 3: Explicit tax lines (already separate) - pass through with mapping
      is_list(opts[:explicit_tax_lines]) ->
        Enum.with_index(opts.explicit_tax_lines, 1)
        |> Enum.map(fn {raw, idx} ->
          build_tax_line_from_mapper(raw, opts, nil, idx)
        end)

      # Scenario 1 & 2: Per-line taxes (array or single)
      is_list(opts[:taxes]) and opts[:taxes] != [] ->
        opts.taxes
        |> Enum.with_index(1)
        |> Enum.map(fn {raw, idx} ->
          build_tax_line_from_mapper(raw, opts, opts[:line_ref], idx)
        end)

      # Scenario 2 alt: Single tax amount field
      opts[:single_tax_amount] ->
        amount = Currency.to_decimal(opts[:single_tax_amount])

        if amount && Decimal.gt?(amount, Decimal.new(0)) do
          [
            build_tax_line(%{
              line_ref: "#{opts[:line_ref]}_tax_1",
              amount: amount,
              source_line_ref: opts[:line_ref],
              tax_behavior: "exclusive"
            })
          ]
        else
          []
        end

      # Scenario 4: Document-level tax (QuickBooks TxnTaxDetail)
      is_map(opts[:taxes]) ->
        build_document_tax_lines(opts)

      true ->
        []
    end
  end

  def emit_tax_lines(_), do: []

  # Handle QuickBooks TxnTaxDetail structure
  defp build_document_tax_lines(%{taxes: %{"TaxLine" => lines}} = opts) when is_list(lines) do
    lines
    |> Enum.with_index(1)
    |> Enum.map(fn {raw, idx} ->
      build_tax_line_from_mapper(raw, opts, nil, idx)
    end)
  end

  defp build_document_tax_lines(%{taxes: %{"TotalTax" => total}} = opts) do
    amount = Currency.to_decimal(total)

    if amount && Decimal.gt?(amount, Decimal.new(0)) do
      [
        build_tax_line(%{
          line_ref: "doc_tax_1",
          amount: amount,
          source_line_ref: nil,
          description: "Tax",
          tax_behavior: opts[:default_tax_behavior] || "exclusive"
        })
      ]
    else
      []
    end
  end

  defp build_document_tax_lines(_), do: []

  # Build tax line using provided mapper function
  defp build_tax_line_from_mapper(raw, %{mapper: mapper}, source_line_ref, idx) do
    mapped = mapper.(raw)

    # Generate line_ref if not provided by mapper
    line_ref =
      mapped[:line_ref] ||
        if source_line_ref do
          "#{source_line_ref}_tax_#{idx}"
        else
          "doc_tax_#{idx}"
        end

    build_tax_line(%{
      line_ref: line_ref,
      description: mapped[:description],
      amount: mapped[:amount],
      source_line_ref: source_line_ref,
      tax_rate_id: mapped[:tax_rate_id],
      tax_behavior: mapped[:tax_behavior] || detect_tax_behavior(raw),
      percent: mapped[:percent],
      taxable_amount: mapped[:taxable_amount],
      taxability_reason: mapped[:taxability_reason],
      jurisdiction: mapped[:jurisdiction],
      jurisdiction_code: mapped[:jurisdiction_code],
      tax_type: mapped[:tax_type],
      tax_code: mapped[:tax_code],
      calculated_by: mapped[:calculated_by]
    })
  end

  defp build_tax_line_from_mapper(raw, _opts, source_line_ref, idx) do
    # No mapper provided - try to build from raw data
    line_ref =
      if source_line_ref do
        "#{source_line_ref}_tax_#{idx}"
      else
        "doc_tax_#{idx}"
      end

    build_tax_line(%{
      line_ref: line_ref,
      amount: raw["amount"] || raw[:amount],
      source_line_ref: source_line_ref,
      tax_behavior: detect_tax_behavior(raw)
    })
  end

  @doc """
  Build a normalized tax line.

  ## Required Options

  - `:amount` - Tax amount (positive)
  - `:tax_behavior` - "inclusive" or "exclusive"

  ## Optional Options

  - `:line_ref` - Unique line reference
  - `:description` - Display name
  - `:source_line_ref` - Parent line reference (nil for document-level)
  - `:tax_rate_id` - Source system rate ID
  - `:percent` - Tax rate percentage
  - `:taxable_amount` - Base amount that was taxed
  - `:jurisdiction` - Jurisdiction name
  - `:jurisdiction_code` - Jurisdiction code
  - `:tax_type` - "state", "county", "district", etc.
  - `:tax_code` - Tax code
  - `:calculated_by` - Tax calculation source
  """
  def build_tax_line(opts) do
    %{
      "line_type" => "tax",
      "line_ref" => opts[:line_ref],
      "description" => opts[:description] || "Tax",
      "amount" => Currency.to_decimal(opts[:amount]),
      "quantity" => 1,
      "source_line_ref" => opts[:source_line_ref],
      "metadata" =>
        %{
          "tax_rate_id" => opts[:tax_rate_id],
          "tax_behavior" => opts[:tax_behavior] || "exclusive",
          "percent" => opts[:percent],
          "taxable_amount" => Currency.to_decimal(opts[:taxable_amount]),
          "taxability_reason" => opts[:taxability_reason],
          "jurisdiction" => opts[:jurisdiction],
          "jurisdiction_code" => opts[:jurisdiction_code],
          "tax_type" => opts[:tax_type],
          "tax_code" => opts[:tax_code],
          "calculated_by" => opts[:calculated_by]
        }
        |> reject_nil_values()
    }
  end

  @doc """
  Build a normalized discount line.

  ## Required Options

  - `:amount` - Discount amount (positive)

  ## Optional Options

  - `:line_ref` - Unique line reference
  - `:description` - Display name
  - `:source_line_ref` - Parent line reference (nil for document-level)
  - `:discount_id` - Coupon/discount ID
  - `:discount_type` - "percent" or "fixed"
  - `:percent` - Discount percentage (if percent-based)
  - `:coupon_code` - Applied coupon code
  - `:applies_to` - Scope information
  """
  def build_discount_line(opts) do
    %{
      "line_type" => "discount",
      "line_ref" => opts[:line_ref],
      "description" => opts[:description] || "Discount",
      "amount" => Currency.to_decimal(opts[:amount]),
      "quantity" => 1,
      "source_line_ref" => opts[:source_line_ref],
      "metadata" =>
        %{
          "discount_id" => opts[:discount_id],
          "discount_type" => opts[:discount_type],
          "percent" => opts[:percent],
          "coupon_code" => opts[:coupon_code],
          "applies_to" => opts[:applies_to],
          "account_id" => opts[:account_id]
        }
        |> reject_nil_values()
    }
  end

  @doc """
  Build a normalized revenue/line_item line.

  ## Required Options

  - `:amount` - Line amount (before tax/discount)

  ## Optional Options

  - `:line_ref` - Unique line reference
  - `:description` - Display name
  - `:quantity` - Quantity
  - `:unit_amount` - Unit price
  - `:sku` - Product/item SKU
  - `:period_start` - Service period start
  - `:period_end` - Service period end
  - `:tax_code` - Item tax code
  - `:product_name` - Product name
  """
  def build_revenue_line(opts) do
    %{
      "line_type" => "line_item",
      "line_ref" => opts[:line_ref],
      "description" => opts[:description] || "Untitled",
      "amount" => Currency.to_decimal(opts[:amount]),
      "quantity" => opts[:quantity] || 1,
      "unit_amount" => Currency.to_decimal(opts[:unit_amount]),
      "sku" => opts[:sku],
      "tax_code" => opts[:tax_code],
      "tax_amount" => Currency.to_decimal(opts[:tax_amount]),
      "taxable_amount" => Currency.to_decimal(opts[:taxable_amount]),
      "tax_rate" => opts[:tax_rate],
      "tax_status" => opts[:tax_status],
      "tax_exempt_reason" => opts[:tax_exempt_reason],
      "amount_includes_tax" => opts[:amount_includes_tax],
      "metadata" =>
        %{
          "period_start" => opts[:period_start],
          "period_end" => opts[:period_end],
          "tax_code" => opts[:tax_code],
          "product_name" => opts[:product_name]
        }
        |> reject_nil_values()
    }
    |> maybe_put_tax_details(opts[:tax_details])
  end

  @doc """
  Build a normalized line-scoped tax detail row.
  """
  def build_tax_detail(opts) do
    %{
      "tax_detail_ref" => opts[:tax_detail_ref],
      "tax_name" => opts[:tax_name] || opts[:description],
      "tax_type" => opts[:tax_type],
      "tax_code" => opts[:tax_code],
      "jurisdiction_name" => opts[:jurisdiction_name] || opts[:jurisdiction],
      "jurisdiction_code" => opts[:jurisdiction_code],
      "jurisdiction_level" => opts[:jurisdiction_level],
      "rate" => opts[:rate],
      "taxable_amount" => Currency.to_decimal(opts[:taxable_amount]),
      "tax_amount" => Currency.to_decimal(opts[:tax_amount] || opts[:amount]),
      "amount_includes_tax" => opts[:amount_includes_tax] || false,
      "provider_key" => opts[:provider_key],
      "provider_tax_rate_ref" => opts[:provider_tax_rate_ref] || opts[:tax_rate_id],
      "provider_detail_ref" => opts[:provider_detail_ref],
      "taxability_reason" => opts[:taxability_reason],
      "ship_to_ref" => opts[:ship_to_ref],
      "ship_from_ref" => opts[:ship_from_ref],
      "fulfillment_ref" => opts[:fulfillment_ref],
      "allocation_ref" => opts[:allocation_ref],
      "metadata" => opts[:metadata] || %{}
    }
    |> reject_nil_values()
  end

  @doc """
  Promotes simple explicit tax lines onto their parent line's native tax fields.

  Connector transforms often receive tax as separate provider rows first. The
  platform still needs editable/reportable line summary fields, so this helper
  derives `tax_amount`, `taxable_amount`, `tax_rate`, `tax_code`,
  `tax_status`, `tax_exempt_reason`, and `amount_includes_tax` for parent lines
  with matching `source_line_ref` tax rows.

  It preserves any native values already set on the parent line.
  """
  def apply_native_tax_summary(lines) when is_list(lines) do
    tax_lines_by_ref =
      lines
      |> filter_by_type("tax")
      |> Enum.filter(&(is_binary(&1["source_line_ref"]) and &1["source_line_ref"] != ""))
      |> Enum.group_by(& &1["source_line_ref"])

    Enum.map(lines, fn line ->
      with type when type in @taxable_parent_line_types <- get_line_type(line),
           line_ref when is_binary(line_ref) and line_ref != "" <- line["line_ref"],
           tax_lines <- Map.get(tax_lines_by_ref, line_ref, []),
           true <-
             tax_lines != [] or CanonicalDoc.normalize_tax_details(line["tax_details"]) != [] do
        merge_native_tax_summary(line, tax_lines)
      else
        _ -> line
      end
    end)
  end

  def apply_native_tax_summary(lines), do: lines

  @doc """
  Build a normalized shipping line.

  ## Required Options

  - `:amount` - Shipping cost (before tax)

  ## Optional Options

  - `:line_ref` - Unique line reference
  - `:description` - Display name
  - `:carrier` - Shipping carrier
  - `:method` - Shipping method
  - `:tracking_number` - Tracking number
  - `:estimated_delivery` - Estimated delivery date
  """
  def build_shipping_line(opts) do
    %{
      "line_type" => "shipping",
      "line_ref" => opts[:line_ref] || "shipping_1",
      "description" => opts[:description] || "Shipping",
      "amount" => Currency.to_decimal(opts[:amount]),
      "quantity" => 1,
      "metadata" =>
        %{
          "carrier" => opts[:carrier],
          "method" => opts[:method],
          "tracking_number" => opts[:tracking_number],
          "estimated_delivery" => opts[:estimated_delivery]
        }
        |> reject_nil_values()
    }
  end

  @doc """
  Build a normalized handling line.

  Handling is represented as a canonical `service` line with handling metadata;
  it is not a first-class canonical line type.

  ## Required Options

  - `:amount` - Handling cost

  ## Optional Options

  - `:line_ref` - Unique line reference
  - `:description` - Display name
  """
  def build_handling_line(opts) do
    %{
      "line_type" => "service",
      "line_ref" => opts[:line_ref] || "handling_1",
      "description" => opts[:description] || "Handling",
      "amount" => Currency.to_decimal(opts[:amount]),
      "quantity" => 1,
      "metadata" => %{
        "component_type" => "handling",
        "source_line_type" => "handling"
      }
    }
  end

  @doc """
  Build a normalized fee line.

  Fees are represented as canonical `service` lines with fee metadata. `fee`
  itself is not a canonical line type, so this keeps provider fees postable by
  the existing revenue/expense policy paths while preserving their source
  semantics for reporting.

  ## Required Options

  - `:amount` - Fee amount

  ## Optional Options

  - `:line_ref` - Unique line reference
  - `:description` - Display name
  - `:fee_type` - "platform", "processing", "service"
  """
  def build_fee_line(opts) do
    %{
      "line_type" => "service",
      "line_ref" => opts[:line_ref] || "fee_1",
      "description" => opts[:description] || "Fee",
      "amount" => Currency.to_decimal(opts[:amount]),
      "quantity" => 1,
      "metadata" =>
        %{
          "component_type" => "fee",
          "source_line_type" => "fee",
          "fee_type" => opts[:fee_type]
        }
        |> reject_nil_values()
    }
  end

  @doc """
  Detect tax behavior from various source formats.

  Returns "inclusive" or "exclusive" based on the source data.
  """
  def detect_tax_behavior(tax_data) when is_map(tax_data) do
    cond do
      tax_data["tax_behavior"] -> tax_data["tax_behavior"]
      tax_data[:tax_behavior] -> tax_data[:tax_behavior]
      tax_data["inclusive"] == true -> "inclusive"
      tax_data["inclusive"] == false -> "exclusive"
      true -> "exclusive"
    end
  end

  def detect_tax_behavior(_), do: "exclusive"

  @doc """
  Ensure all lines have unique line_refs, generating them if needed.

  ## Examples

      lines = ensure_unique_line_refs(lines)
  """
  def ensure_unique_line_refs(lines) when is_list(lines) do
    lines
    |> Enum.with_index(1)
    |> Enum.map(fn {line, idx} ->
      line_ref = line["line_ref"] || generate_line_ref(line, idx)
      Map.put(line, "line_ref", line_ref)
    end)
  end

  defp generate_line_ref(%{"line_type" => type}, idx), do: "#{type}_#{idx}"
  defp generate_line_ref(_, idx), do: "line_#{idx}"

  @doc """
  Filter lines by line_type.

  Handles both atom keys (from struct lines) and string keys (from normalized lines).

  ## Examples

      tax_lines = filter_by_type(lines, "tax")
      revenue_lines = filter_by_type(lines, "line_item")
  """
  def filter_by_type(lines, type) when is_list(lines) and is_binary(type) do
    Enum.filter(lines, fn line ->
      get_line_type(line) == type
    end)
  end

  defp get_line_type(%{line_type: type}) when is_binary(type), do: type
  defp get_line_type(%{"line_type" => type}) when is_binary(type), do: type
  defp get_line_type(_), do: nil

  @doc """
  Sum amounts for lines of a specific type.

  ## Examples

      tax_total = sum_by_type(lines, "tax")
  """
  def sum_by_type(lines, type) when is_list(lines) and is_binary(type) do
    lines
    |> filter_by_type(type)
    |> Enum.map(& &1["amount"])
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce(Decimal.new(0), &Decimal.add/2)
  end

  defp merge_native_tax_summary(line, tax_lines) do
    line =
      Enum.reduce(native_tax_summary(line, tax_lines), line, fn {key, value}, acc ->
        cond do
          value in [nil, ""] -> acc
          Map.get(acc, key) in [nil, ""] -> Map.put(acc, key, value)
          true -> acc
        end
      end)

    merge_line_tax_details(line, tax_lines)
  end

  defp native_tax_summary(line, tax_lines) do
    case CanonicalDoc.normalize_tax_details(line["tax_details"]) do
      [_ | _] = details ->
        native_tax_summary_from_details(line, details)

      [] ->
        native_tax_summary_from_tax_lines(line, tax_lines)
    end
  end

  defp native_tax_summary_from_tax_lines(line, tax_lines) do
    tax_amount =
      tax_lines
      |> Enum.map(&Currency.to_decimal(&1["amount"]))
      |> Currency.sum_decimals()

    metadata = Enum.map(tax_lines, &(Map.get(&1, "metadata") || %{}))

    taxable_amount =
      metadata
      |> Enum.map(&Currency.to_decimal(&1["taxable_amount"]))
      |> Enum.reject(&is_nil/1)
      |> shared_decimal()
      |> Kernel.||(Currency.to_decimal(line["amount"]))

    provider_rate =
      metadata
      |> Enum.map(fn fields ->
        case Decimal.cast(fields["percent"]) do
          {:ok, percent} -> Decimal.div(percent, Decimal.new(100))
          :error -> nil
        end
      end)
      |> Enum.reject(&is_nil/1)
      |> shared_decimal()

    effective_rate =
      if taxable_amount && Decimal.gt?(taxable_amount, Decimal.new(0)) do
        tax_amount
        |> Decimal.div(taxable_amount)
        |> Decimal.round(6, :half_up)
      end

    reason = first_metadata_value(metadata, ["taxability_reason"])

    tax_status =
      cond do
        Decimal.gt?(tax_amount, Decimal.new(0)) ->
          "taxable"

        reason in ["zero_rated", "reverse_charge"] ->
          reason

        reason not in [nil, ""] ->
          "exempt"

        true ->
          "not_applicable"
      end

    %{
      "tax_amount" => tax_amount,
      "taxable_amount" => taxable_amount,
      "tax_rate" => provider_rate || effective_rate,
      "tax_code" => first_metadata_value(metadata, ["tax_code", "tax_rate_id"]),
      "tax_status" => tax_status,
      "tax_exempt_reason" => if(tax_status == "taxable", do: nil, else: reason),
      "amount_includes_tax" => Enum.any?(metadata, &(&1["tax_behavior"] == "inclusive"))
    }
  end

  defp native_tax_summary_from_details(line, details) do
    tax_amount =
      details
      |> Enum.map(&Currency.to_decimal(&1["tax_amount"]))
      |> Currency.sum_decimals()

    taxable_amount =
      details
      |> Enum.map(&Currency.to_decimal(&1["taxable_amount"]))
      |> Enum.reject(&is_nil/1)
      |> shared_decimal()
      |> Kernel.||(Currency.to_decimal(line["amount"]))

    detail_rate =
      details
      |> Enum.map(fn detail ->
        case Decimal.cast(detail["rate"]) do
          {:ok, rate} -> rate
          :error -> nil
        end
      end)
      |> Enum.reject(&is_nil/1)
      |> shared_decimal()

    effective_rate =
      if taxable_amount && Decimal.gt?(taxable_amount, Decimal.new(0)) do
        tax_amount
        |> Decimal.div(taxable_amount)
        |> Decimal.round(6, :half_up)
      end

    reason = first_metadata_value(details, ["taxability_reason"])

    tax_status =
      cond do
        Decimal.gt?(tax_amount, Decimal.new(0)) ->
          "taxable"

        reason in ["zero_rated", "reverse_charge"] ->
          reason

        reason not in [nil, ""] ->
          "exempt"

        true ->
          "not_applicable"
      end

    %{
      "tax_amount" => tax_amount,
      "taxable_amount" => taxable_amount,
      "tax_rate" => detail_rate || effective_rate,
      "tax_code" => first_metadata_value(details, ["tax_code", "provider_tax_rate_ref"]),
      "tax_status" => tax_status,
      "tax_exempt_reason" => if(tax_status == "taxable", do: nil, else: reason),
      "amount_includes_tax" => Enum.any?(details, &(&1["amount_includes_tax"] == true))
    }
  end

  defp shared_decimal([]), do: nil

  defp shared_decimal([first | rest]) do
    if Enum.all?(rest, &Decimal.equal?(&1, first)), do: first
  end

  defp first_metadata_value(metadata, keys) do
    Enum.find_value(metadata, fn fields ->
      Enum.find_value(keys, fn key ->
        value = fields[key]
        if value not in [nil, ""], do: value
      end)
    end)
  end

  defp merge_line_tax_details(line, tax_lines) do
    existing = CanonicalDoc.normalize_tax_details(line["tax_details"])

    details =
      case existing do
        [_ | _] -> existing
        [] -> tax_lines_to_details(tax_lines)
      end

    if details == [], do: line, else: Map.put(line, "tax_details", details)
  end

  defp tax_lines_to_details(tax_lines) do
    tax_lines
    |> Enum.with_index(1)
    |> Enum.map(fn {line, idx} -> tax_line_to_detail(line, idx) end)
    |> CanonicalDoc.normalize_tax_details()
  end

  defp tax_line_to_detail(line, idx) do
    metadata = Map.get(line, "metadata") || %{}
    tax_behavior = metadata["tax_behavior"] || "exclusive"

    build_tax_detail(%{
      tax_detail_ref: line["line_ref"] || "tax_detail_#{idx}",
      tax_name: line["description"],
      tax_type: metadata["tax_type"],
      tax_code: metadata["tax_code"],
      jurisdiction_name: metadata["jurisdiction"],
      jurisdiction_code: metadata["jurisdiction_code"],
      rate: percent_to_rate(metadata["percent"]),
      taxable_amount: metadata["taxable_amount"],
      tax_amount: line["amount"],
      amount_includes_tax: tax_behavior == "inclusive",
      provider_key: metadata["calculated_by"],
      provider_tax_rate_ref: metadata["tax_rate_id"],
      provider_detail_ref: line["line_ref"],
      taxability_reason: metadata["taxability_reason"],
      metadata: metadata
    })
  end

  defp percent_to_rate(nil), do: nil

  defp percent_to_rate(percent) do
    case Decimal.cast(percent) do
      {:ok, decimal} -> Decimal.div(decimal, Decimal.new(100))
      :error -> nil
    end
  end

  defp maybe_put_tax_details(line, details) do
    case CanonicalDoc.normalize_tax_details(details) do
      [] -> line
      normalized -> Map.put(line, "tax_details", normalized)
    end
  end

  defp reject_nil_values(map) do
    map
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end
end
