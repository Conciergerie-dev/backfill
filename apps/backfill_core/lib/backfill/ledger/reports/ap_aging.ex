# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.ApAging do
  @moduledoc """
  Accounts Payable Aging Report generator.

  Groups open vendor bills by vendor into aging buckets (Current, 1-30, 31-60,
  61-90, 90+ days past due) based on `due_date`. Amounts are the remaining
  obligation after payments, reconstructed from dated history where available.
  """

  alias Backfill.Domains.Platform
  alias Backfill.Ledger.Reports.AgingHistory
  alias Backfill.TenantContext

  @doc """
  Generate an AP aging report as of the given date.

  ## Options
    * `:sort_by` - Column to sort by (default: `:vendor_name`)
    * `:sort_dir` - Sort direction, `:asc` or `:desc` (default: `:asc`)
  """
  def generate(tenant_id, %Date{} = as_of_date, opts \\ []) when is_binary(tenant_id) do
    sort_by = Keyword.get(opts, :sort_by, :vendor_name)
    sort_dir = Keyword.get(opts, :sort_dir, :asc)

    TenantContext.with(tenant_id, fn ->
      functional_currency =
        Platform.get_tenant!(tenant_id, tenant: tenant_id, authorize?: false).functional_currency

      {bills, history} = AgingHistory.open_documents(tenant_id, :vendor_bill, as_of_date)
      rows = build_vendor_rows(bills, as_of_date)
      sorted_rows = sort_rows(rows, sort_by, sort_dir)

      build_report(
        tenant_id,
        as_of_date,
        sorted_rows,
        sort_by,
        sort_dir,
        functional_currency
      )
      |> Map.merge(history)
    end)
  end

  defp build_vendor_rows(bills, as_of_date) do
    bills
    |> Enum.group_by(&{&1.vendor_identity, &1.currency})
    |> Enum.map(fn {{vendor_identity, currency}, vendor_bills} ->
      first = hd(vendor_bills)

      bill_details =
        Enum.map(vendor_bills, fn bill ->
          days = days_outstanding(as_of_date, bill.due_date)
          bucket = bucket_for_days(days)

          %{
            id: bill.id,
            document_number: bill.document_number,
            bill_date: bill.bill_date,
            due_date: bill.due_date,
            total_amount: ensure_decimal(bill.balance_due),
            original_total_amount: bill.total_amount,
            historical_complete?: bill.historical_complete?,
            currency: bill.currency,
            bucket: bucket,
            days_outstanding: days
          }
        end)

      buckets = sum_buckets(bill_details)

      total =
        Enum.reduce(bill_details, Decimal.new(0), fn bill, acc ->
          Decimal.add(acc, bill.total_amount)
        end)

      %{
        vendor_id: first.vendor_id,
        vendor_identity: vendor_identity,
        vendor_name: first.vendor_name || "Unassigned",
        vendor_email: first.vendor_email,
        currency: currency,
        bills: bill_details,
        bill_count: length(bill_details),
        total: total,
        current: buckets.current,
        days_1_30: buckets.days_1_30,
        days_31_60: buckets.days_31_60,
        days_61_90: buckets.days_61_90,
        days_90_plus: buckets.days_90_plus
      }
    end)
  end

  defp days_outstanding(_as_of_date, nil), do: 0

  defp days_outstanding(as_of_date, due_date) do
    diff = Date.diff(as_of_date, due_date)
    max(diff, 0)
  end

  defp bucket_for_days(days) when days <= 0, do: :current
  defp bucket_for_days(days) when days in 1..30, do: :days_1_30
  defp bucket_for_days(days) when days in 31..60, do: :days_31_60
  defp bucket_for_days(days) when days in 61..90, do: :days_61_90
  defp bucket_for_days(_days), do: :days_90_plus

  defp sum_buckets(bill_details) do
    zero = Decimal.new(0)

    Enum.reduce(
      bill_details,
      %{current: zero, days_1_30: zero, days_31_60: zero, days_61_90: zero, days_90_plus: zero},
      fn bill, acc ->
        Map.update!(acc, bill.bucket, &Decimal.add(&1, bill.total_amount))
      end
    )
  end

  defp sort_rows(rows, sort_by, sort_dir) do
    Enum.sort_by(rows, &sort_key(&1, sort_by), sort_comparator(sort_dir))
  end

  defp sort_key(row, :vendor_name), do: String.downcase(row.vendor_name)
  defp sort_key(row, :total), do: Decimal.to_float(row.total)
  defp sort_key(row, :current), do: Decimal.to_float(row.current)
  defp sort_key(row, :days_1_30), do: Decimal.to_float(row.days_1_30)
  defp sort_key(row, :days_31_60), do: Decimal.to_float(row.days_31_60)
  defp sort_key(row, :days_61_90), do: Decimal.to_float(row.days_61_90)
  defp sort_key(row, :days_90_plus), do: Decimal.to_float(row.days_90_plus)
  defp sort_key(row, _), do: String.downcase(row.vendor_name)

  defp sort_comparator(:desc), do: :desc
  defp sort_comparator(_), do: :asc

  defp build_report(tenant_id, as_of_date, rows, sort_by, sort_dir, functional_currency) do
    zero = Decimal.new(0)
    totals_by_currency = totals_by_currency(rows, :bills, :total_amount)
    legacy_totals = single_currency_totals(totals_by_currency, zero)
    functional_totals = Map.get(totals_by_currency, functional_currency)

    functional_totals_complete? =
      map_size(totals_by_currency) == 0 or
        (map_size(totals_by_currency) == 1 and not is_nil(functional_totals))

    %{
      tenant_id: tenant_id,
      as_of_date: as_of_date,
      rows: rows,
      sort_by: sort_by,
      sort_dir: sort_dir,
      functional_currency: functional_currency,
      totals_by_currency: totals_by_currency,
      functional_totals_complete?: functional_totals_complete?,
      functional_total_outstanding:
        if(functional_totals_complete?,
          do: if(functional_totals, do: functional_totals.total_outstanding, else: zero)
        ),
      functional_total_overdue:
        if(functional_totals_complete?,
          do: if(functional_totals, do: functional_totals.total_overdue, else: zero)
        ),
      total_outstanding: legacy_totals.total_outstanding,
      total_overdue: legacy_totals.total_overdue,
      vendor_count: rows |> Enum.map(& &1.vendor_identity) |> Enum.uniq() |> length(),
      weighted_avg_days_outstanding: legacy_totals.weighted_avg_days_outstanding,
      total_current: legacy_totals.total_current,
      total_1_30: legacy_totals.total_1_30,
      total_31_60: legacy_totals.total_31_60,
      total_61_90: legacy_totals.total_61_90,
      total_90_plus: legacy_totals.total_90_plus
    }
  end

  defp totals_by_currency(rows, detail_key, amount_key) do
    rows
    |> Enum.group_by(& &1.currency)
    |> Map.new(fn {currency, currency_rows} ->
      total_outstanding = sum_rows(currency_rows, :total)
      total_current = sum_rows(currency_rows, :current)

      all_details = Enum.flat_map(currency_rows, &Map.fetch!(&1, detail_key))
      weighted_avg = weighted_average(all_details, amount_key, total_outstanding)

      {currency,
       %{
         currency: currency,
         total_outstanding: total_outstanding,
         total_overdue: Decimal.sub(total_outstanding, total_current),
         total_current: total_current,
         total_1_30: sum_rows(currency_rows, :days_1_30),
         total_31_60: sum_rows(currency_rows, :days_31_60),
         total_61_90: sum_rows(currency_rows, :days_61_90),
         total_90_plus: sum_rows(currency_rows, :days_90_plus),
         weighted_avg_days_outstanding: weighted_avg
       }}
    end)
  end

  defp weighted_average(details, amount_key, total_outstanding) do
    case Decimal.compare(total_outstanding, 0) do
      :eq -> 0.0
      _nonzero -> weighted_average_nonzero(details, amount_key, total_outstanding)
    end
  end

  defp weighted_average_nonzero(details, amount_key, total_outstanding) do
    weighted_sum =
      Enum.reduce(details, Decimal.new(0), fn detail, acc ->
        amount = Map.fetch!(detail, amount_key)
        Decimal.add(acc, Decimal.mult(amount, Decimal.new(detail.days_outstanding)))
      end)

    Decimal.to_float(Decimal.div(weighted_sum, total_outstanding))
  end

  defp single_currency_totals(totals_by_currency, zero) do
    case Map.values(totals_by_currency) do
      [] ->
        %{
          total_outstanding: zero,
          total_overdue: zero,
          total_current: zero,
          total_1_30: zero,
          total_31_60: zero,
          total_61_90: zero,
          total_90_plus: zero,
          weighted_avg_days_outstanding: 0.0
        }

      [totals] ->
        totals

      _multiple ->
        %{
          total_outstanding: nil,
          total_overdue: nil,
          total_current: nil,
          total_1_30: nil,
          total_31_60: nil,
          total_61_90: nil,
          total_90_plus: nil,
          weighted_avg_days_outstanding: nil
        }
    end
  end

  defp sum_rows(rows, field) do
    Enum.reduce(rows, Decimal.new(0), &Decimal.add(Map.fetch!(&1, field), &2))
  end

  defp ensure_decimal(%Decimal{} = d), do: d
  defp ensure_decimal(nil), do: Decimal.new(0)
  defp ensure_decimal(other), do: Decimal.new(other)
end
