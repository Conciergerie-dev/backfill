# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.TotalsReconciliation do
  @moduledoc """
  Builds a reconciliation baseline for canonical document totals.

  The report compares three sources when available:

  - compatibility totals from the latest canonical payload
  - current resource rollups / derived document totals
  - persisted calculation metadata totals

  Covers every workflow-backed document doctype (invoice, sales_receipt,
  vendor_bill, credit_memo, vendor_credit, quote, sales_order,
  purchase_order, refund_receipt, expense) so totals migration work can
  measure drift uniformly across the read surface.
  """

  import Ash.Query

  alias Backfill.Resources.CanonicalVersion

  alias Backfill.Resources.Finance.{
    CreditMemo,
    Expense,
    Invoice,
    PurchaseOrder,
    Quote,
    RefundReceipt,
    SalesOrder,
    SalesReceipt,
    VendorBill,
    VendorCredit
  }

  alias Decimal, as: D

  # Per-doctype config:
  #   :resource     — Ash resource module
  #   :load_lines   — whether to eager-load `:document_lines` for line-derived totals fallback
  @doctype_resources %{
    invoice: %{resource: Invoice, load_lines: false},
    sales_receipt: %{resource: SalesReceipt, load_lines: true},
    vendor_bill: %{resource: VendorBill, load_lines: true},
    credit_memo: %{resource: CreditMemo, load_lines: true},
    vendor_credit: %{resource: VendorCredit, load_lines: true},
    quote: %{resource: Quote, load_lines: true},
    purchase_order: %{resource: PurchaseOrder, load_lines: true},
    sales_order: %{resource: SalesOrder, load_lines: false},
    refund_receipt: %{resource: RefundReceipt, load_lines: false},
    expense: %{resource: Expense, load_lines: true}
  }

  @supported_types Map.keys(@doctype_resources)

  @doc false
  def supported_types, do: @supported_types
  @legacy_keys [:subtotal, :tax, :discounts, :total]
  @extra_calc_keys [:shipping, :fee, :duty, :withholding, :rounding]
  @default_tolerance D.new("0.01")
  @default_batch_size 500

  @type classification ::
          :match | :within_tolerance | :mismatch | :needs_review | :identity_broken

  @spec report(String.t(), keyword()) :: map()
  def report(tenant_id, opts \\ []) when is_binary(tenant_id) do
    classified_at = Keyword.get(opts, :classified_at, DateTime.utc_now())
    tolerance = Keyword.get(opts, :tolerance, @default_tolerance)
    document_types = Keyword.get(opts, :document_types, @supported_types)
    batch_size = Keyword.get(opts, :batch_size, @default_batch_size)

    rows =
      document_types
      |> Enum.flat_map(&load_rows(tenant_id, &1, tolerance, classified_at, batch_size))

    %{
      classified_at: classified_at,
      tolerance: D.to_string(tolerance),
      rows: rows,
      counts: count_rows(rows)
    }
  end

  @doc false
  @spec classify_entry(map(), keyword()) :: map()
  def classify_entry(entry, opts \\ []) when is_map(entry) do
    tolerance = Keyword.get(opts, :tolerance, @default_tolerance)
    compatibility = normalize_compatibility_totals(entry[:compatibility_totals])
    resource = normalize_compatibility_totals(entry[:resource_totals])
    calculation = normalize_calculation_totals(entry[:calculation_totals])
    doc_currency = entry[:currency]

    comparisons =
      [
        compare_totals(:compatibility, compatibility, :resource, resource, tolerance),
        compare_totals(:compatibility, compatibility, :calculation, calculation, tolerance),
        compare_totals(:resource, resource, :calculation, calculation, tolerance)
      ]
      |> Enum.reject(&is_nil/1)

    identity_broken? =
      identity_broken?(compatibility || resource, calculation, tolerance)

    classification =
      cond do
        currency_mismatch?(doc_currency, calculation) ->
          :needs_review

        identity_broken? ->
          :identity_broken

        comparisons == [] ->
          single_source_classification(
            entry[:document_type],
            compatibility,
            resource,
            calculation
          )

        Enum.any?(comparisons, &(&1.status == :mismatch)) ->
          :mismatch

        Enum.any?(comparisons, &(&1.status == :within_tolerance)) ->
          :within_tolerance

        true ->
          :match
      end

    Map.merge(entry, %{
      compatibility_totals: compatibility,
      resource_totals: resource,
      calculation_totals: calculation,
      classification: classification,
      comparisons: comparisons,
      identity_broken: identity_broken?
    })
  end

  defp load_rows(tenant_id, document_type, tolerance, classified_at, batch_size) do
    case Map.fetch(@doctype_resources, document_type) do
      {:ok, %{resource: resource, load_lines: load_lines?}} ->
        load_rows_for_resource(
          tenant_id,
          document_type,
          resource,
          load_lines?,
          tolerance,
          classified_at,
          batch_size
        )

      :error ->
        []
    end
  end

  defp load_rows_for_resource(
         tenant_id,
         document_type,
         resource,
         load_lines?,
         tolerance,
         classified_at,
         batch_size
       ) do
    customize_query =
      if load_lines?, do: &Ash.Query.load(&1, :document_lines), else: & &1

    resource
    |> stream_batches(tenant_id, batch_size, customize_query)
    |> Stream.flat_map(fn batch ->
      latest_versions = latest_versions_by_document(tenant_id, Enum.map(batch, & &1.id))

      Enum.map(batch, fn document ->
        version = Map.get(latest_versions, document.id)
        payload = version && version.payload
        total_amount = document_total_amount(document_type, document)

        %{
          document_type: document_type,
          document_id: document.id,
          source_id: document.source_id,
          currency: document.currency,
          classified_at: classified_at,
          compatibility_totals: payload && payload["totals"],
          persisted_rollups: %{
            subtotal: Map.get(document, :subtotal),
            tax: Map.get(document, :tax_amount),
            discounts: Map.get(document, :discount_amount),
            total: Map.get(document, :total_amount)
          },
          resource_totals: trusted_resource_totals(document_type, document, total_amount),
          calculation_totals: get_in(payload || %{}, ["metadata", "calculation", "totals"])
        }
        |> classify_entry(tolerance: tolerance)
      end)
    end)
    |> Enum.to_list()
  end

  # Expense keeps `:amount` as the authoritative legacy gross-amount field while
  # `:total_amount` is the new rollup-set peer. Prefer total_amount, fall back
  # to amount for pre-backfill rows.
  defp document_total_amount(:expense, document) do
    Map.get(document, :total_amount) || Map.get(document, :amount)
  end

  defp document_total_amount(_document_type, document), do: Map.get(document, :total_amount)

  defp trusted_resource_totals(:sales_receipt, document, _total_amount) do
    trusted_sales_receipt_resource_totals(document)
  end

  defp trusted_resource_totals(:expense, document, total_amount) do
    total = decimal_or_nil(total_amount)
    tax = decimal_or_zero(Map.get(document, :tax_amount))
    discounts = decimal_or_zero(Map.get(document, :discount_amount))

    subtotal =
      case Map.get(document, :subtotal) do
        %D{} = persisted_subtotal ->
          persisted_subtotal

        nil when is_nil(total) ->
          nil

        nil ->
          total
          |> D.sub(tax)
          |> D.add(discounts)

        value ->
          decimal_or_nil(value)
      end

    case {subtotal, tax, discounts, total} do
      {%D{} = subtotal, %D{} = tax, %D{} = discounts, %D{} = total} ->
        %{
          "subtotal" => subtotal,
          "tax" => tax,
          "discounts" => discounts,
          "total" => total
        }

      _ ->
        nil
    end
  end

  defp trusted_resource_totals(_document_type, document, total_amount) do
    case {
      Map.get(document, :subtotal),
      Map.get(document, :tax_amount),
      Map.get(document, :discount_amount)
    } do
      {%D{} = subtotal, %D{} = tax, %D{} = discounts} ->
        %{
          "subtotal" => subtotal,
          "tax" => tax,
          "discounts" => discounts,
          "total" => total_amount
        }

      _ ->
        nil
    end
  end

  defp stream_batches(resource, tenant_id, batch_size, customize_query) do
    Stream.unfold(:start, fn
      :done ->
        nil

      cursor ->
        query =
          resource
          |> Ash.Query.sort(id: :asc)
          |> Ash.Query.limit(batch_size)
          |> maybe_after_cursor(cursor)
          |> customize_query.()

        case Ash.read!(query, tenant: tenant_id, authorize?: false) do
          [] ->
            nil

          rows when length(rows) < batch_size ->
            {rows, :done}

          rows ->
            {rows, List.last(rows).id}
        end
    end)
  end

  defp maybe_after_cursor(query, :start), do: query

  defp maybe_after_cursor(query, last_id) do
    filter(query, id > ^last_id)
  end

  defp trusted_sales_receipt_resource_totals(sales_receipt) do
    cond do
      sales_receipt_rollups_persisted?(sales_receipt) ->
        %{
          "subtotal" => Map.get(sales_receipt, :subtotal),
          "tax" => Map.get(sales_receipt, :tax_amount),
          "discounts" => Map.get(sales_receipt, :discount_amount),
          "total" => Map.get(sales_receipt, :total_amount)
        }

      sales_receipt_has_lines?(sales_receipt) ->
        derive_sales_receipt_totals_from_lines(sales_receipt)

      true ->
        nil
    end
  end

  defp derive_sales_receipt_totals_from_lines(sales_receipt) do
    lines = List.wrap(Map.get(sales_receipt, :document_lines, []))

    {subtotal, tax, discounts} =
      Enum.reduce(lines, {D.new("0"), D.new("0"), D.new("0")}, fn line,
                                                                  {subtotal, tax, discounts} ->
        amount = decimal_or_zero(Map.get(line, :amount))

        case Map.get(line, :line_type) do
          :tax -> {subtotal, D.add(tax, amount), discounts}
          "tax" -> {subtotal, D.add(tax, amount), discounts}
          :discount -> {subtotal, tax, D.add(discounts, amount)}
          "discount" -> {subtotal, tax, D.add(discounts, amount)}
          _ -> {D.add(subtotal, amount), tax, discounts}
        end
      end)

    total =
      Map.get(sales_receipt, :total_amount) ||
        subtotal |> D.sub(discounts) |> D.add(tax)

    %{
      "subtotal" => subtotal,
      "tax" => tax,
      "discounts" => discounts,
      "total" => total
    }
  end

  defp latest_versions_by_document(_tenant_id, []), do: %{}

  defp latest_versions_by_document(tenant_id, document_ids) do
    CanonicalVersion
    |> filter(document_id in ^document_ids and latest == true)
    |> Ash.read!(tenant: tenant_id, authorize?: false)
    |> Map.new(&{&1.document_id, &1})
  end

  defp normalize_compatibility_totals(nil), do: nil

  defp normalize_compatibility_totals(totals) when is_map(totals) do
    normalized =
      Enum.reduce(@legacy_keys, %{}, fn key, acc ->
        value = map_get(totals, Atom.to_string(key)) || map_get(totals, key)

        if is_nil(value) do
          acc
        else
          Map.put(acc, key, decimal_or_nil(value))
        end
      end)

    if map_size(normalized) == 0, do: nil, else: normalized
  end

  defp normalize_compatibility_totals(_), do: nil

  defp normalize_calculation_totals(nil), do: nil

  defp normalize_calculation_totals(totals) when is_map(totals) do
    normalized =
      %{
        subtotal: decimal_or_nil(fetch_value(totals, :subtotal)),
        tax: decimal_or_nil(fetch_value(totals, :tax)),
        discounts: decimal_or_nil(fetch_value(totals, :discount)),
        total: decimal_or_nil(fetch_value(totals, :total)),
        currency: fetch_value(totals, :currency)
      }
      |> Map.merge(%{
        shipping: decimal_or_zero(fetch_value(totals, :shipping)),
        fee: decimal_or_zero(fetch_value(totals, :fee)),
        duty: decimal_or_zero(fetch_value(totals, :duty)),
        withholding: decimal_or_zero(fetch_value(totals, :withholding)),
        rounding: decimal_or_zero(fetch_value(totals, :rounding))
      })

    if Enum.all?(@legacy_keys, &is_nil(normalized[&1])) and is_nil(normalized.currency) do
      nil
    else
      normalized
    end
  end

  defp normalize_calculation_totals(_), do: nil

  defp compare_totals(_left_name, nil, _right_name, _right, _tolerance), do: nil
  defp compare_totals(_left_name, _left, _right_name, nil, _tolerance), do: nil

  defp compare_totals(left_name, left, right_name, right, tolerance) do
    diffs =
      @legacy_keys
      |> Enum.flat_map(fn key ->
        case {left[key], right[key]} do
          {%D{} = left_value, %D{} = right_value} ->
            exact? = D.equal?(left_value, right_value)
            diff = abs_diff(left_value, right_value)

            [
              %{
                key: key,
                left: left_value,
                right: right_value,
                exact: exact?,
                within_tolerance: D.compare(diff, tolerance) != :gt,
                diff: diff
              }
            ]

          _ ->
            []
        end
      end)

    if diffs == [] do
      nil
    else
      status =
        cond do
          Enum.all?(diffs, & &1.exact) -> :match
          Enum.all?(diffs, & &1.within_tolerance) -> :within_tolerance
          true -> :mismatch
        end

      %{
        left: left_name,
        right: right_name,
        status: status,
        diffs: diffs
      }
    end
  end

  defp identity_broken?(nil, _calculation, _tolerance), do: false
  defp identity_broken?(_legacy_like, nil, _tolerance), do: false

  defp identity_broken?(legacy_like, calculation, tolerance) do
    with %D{} = subtotal <- legacy_like[:subtotal],
         %D{} = tax <- legacy_like[:tax],
         %D{} = discounts <- legacy_like[:discounts],
         %D{} = total <- legacy_like[:total] do
      identity_total = subtotal |> D.add(tax) |> D.sub(discounts)
      diff = abs_diff(identity_total, total)

      D.compare(diff, tolerance) == :gt and
        Enum.any?(@extra_calc_keys, &(D.compare(calculation[&1], D.new(0)) != :eq))
    else
      _ -> false
    end
  end

  defp currency_mismatch?(_doc_currency, nil), do: false
  defp currency_mismatch?(nil, _calculation), do: false

  defp currency_mismatch?(doc_currency, calculation) do
    case calculation[:currency] do
      nil -> false
      calc_currency -> calc_currency != doc_currency
    end
  end

  defp single_source_classification(document_type, compatibility, resource, calculation) do
    case available_sources(compatibility, resource, calculation) do
      [{:compatibility, totals}] ->
        if trusted_compatibility_totals?(document_type, totals), do: :match, else: :needs_review

      [{:resource, totals}] ->
        if full_legacy_totals?(totals), do: :match, else: :needs_review

      _ ->
        :needs_review
    end
  end

  defp available_sources(compatibility, resource, calculation) do
    [
      compatibility && {:compatibility, compatibility},
      resource && {:resource, resource},
      calculation && {:calculation, calculation}
    ]
    |> Enum.reject(&is_nil/1)
  end

  defp full_legacy_totals?(totals) when is_map(totals) do
    Enum.all?(@legacy_keys, &match?(%D{}, Map.get(totals, &1)))
  end

  defp full_legacy_totals?(_), do: false

  defp trusted_compatibility_totals?(document_type, totals) do
    full_legacy_totals?(totals) and not suspicious_compatibility_totals?(document_type, totals)
  end

  # Some legacy-only invoice cohorts carried `subtotal = 0, tax = total`, which
  # passes the legacy identity check but renders obviously wrong once promoted to
  # first-class rollups. Keep those blocked for manual review instead of trusting
  # them as a migration source.
  defp suspicious_compatibility_totals?(:invoice, totals) do
    case {Map.get(totals, :subtotal), Map.get(totals, :tax), Map.get(totals, :total)} do
      {%D{} = subtotal, %D{} = tax, %D{} = total} ->
        D.equal?(subtotal, D.new(0)) and D.compare(tax, D.new(0)) == :gt and D.equal?(tax, total)

      _ ->
        false
    end
  end

  defp suspicious_compatibility_totals?(_document_type, _totals), do: false

  defp count_rows(rows) do
    base =
      %{
        match: 0,
        within_tolerance: 0,
        mismatch: 0,
        needs_review: 0,
        identity_broken: 0
      }

    rows
    |> Enum.reduce(base, fn row, acc ->
      Map.update!(acc, row.classification, &(&1 + 1))
    end)
    |> Map.put(:total, length(rows))
  end

  defp map_get(map, key) when is_map(map), do: Map.get(map, key)

  defp fetch_value(map, key) when is_atom(key) do
    map_get(map, key) || map_get(map, Atom.to_string(key))
  end

  defp sales_receipt_rollups_persisted?(sales_receipt) do
    Enum.all?(
      [
        Map.get(sales_receipt, :subtotal),
        Map.get(sales_receipt, :tax_amount),
        Map.get(sales_receipt, :discount_amount)
      ],
      &match?(%D{}, &1)
    )
  end

  defp sales_receipt_has_lines?(sales_receipt) do
    case Map.get(sales_receipt, :document_lines) do
      %Ash.NotLoaded{} -> false
      nil -> false
      [] -> false
      lines when is_list(lines) -> true
      _ -> false
    end
  end

  defp decimal_or_nil(nil), do: nil
  defp decimal_or_nil(%D{} = value), do: value
  defp decimal_or_nil(value) when is_binary(value), do: D.new(value)
  defp decimal_or_nil(value) when is_integer(value), do: D.new(value)

  defp decimal_or_nil(value) when is_float(value) do
    value
    |> :erlang.float_to_binary([:compact, decimals: 6])
    |> D.new()
  end

  defp decimal_or_nil(_), do: nil

  defp decimal_or_zero(nil), do: D.new(0)
  defp decimal_or_zero(value), do: decimal_or_nil(value) || D.new(0)

  defp abs_diff(%D{} = left, %D{} = right) do
    left
    |> D.sub(right)
    |> D.abs()
  end
end
