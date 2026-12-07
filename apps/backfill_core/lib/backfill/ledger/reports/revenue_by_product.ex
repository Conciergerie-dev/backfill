# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.RevenueByProduct do
  @moduledoc """
  Revenue by Product Report generator.

  Groups invoice line items by product dimension, showing total revenue,
  quantity sold, average unit price, and percentage of total per product.
  """

  import Ecto.Query

  alias Backfill.Ledger.Reports.{CurrencyGuard, FunctionalAmounts}
  alias Backfill.Repo
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.DocumentLine
  alias Backfill.Resources.Finance.Invoice
  alias Backfill.TenantContext

  @doc """
  Generate a revenue by product report for the given date range.

  ## Options
    * `:sort_by` - Column to sort by (default: `:total_revenue`)
    * `:sort_dir` - Sort direction, `:asc` or `:desc` (default: `:desc`)
  """
  def generate(tenant_id, %Date{} = start_date, %Date{} = end_date, opts \\ [])
      when is_binary(tenant_id) do
    sort_by = Keyword.get(opts, :sort_by, :total_revenue)
    sort_dir = Keyword.get(opts, :sort_dir, :desc)

    TenantContext.with(tenant_id, fn ->
      lines = fetch_lines(tenant_id, start_date, end_date)
      reporting_currency = CurrencyGuard.functional_currency!(tenant_id)

      lines =
        Enum.map(lines, fn line ->
          Map.put(
            line,
            :report_amount,
            FunctionalAmounts.resolve!(line, reporting_currency, "Revenue by Product Report")
          )
        end)

      rows = build_product_rows(lines)
      sorted_rows = sort_rows(rows, sort_by, sort_dir)
      build_report(start_date, end_date, sorted_rows, sort_by, sort_dir, reporting_currency)
    end)
  end

  defp fetch_lines(tenant_id, start_date, end_date) do
    functional_amounts = FunctionalAmounts.by_source_line_query(tenant_id)

    from(dl in DocumentLine,
      inner_join: cv in CanonicalVersion,
      on: cv.id == dl.version_id and cv.tenant_id == ^tenant_id,
      inner_join: i in Invoice,
      on: i.id == cv.document_id and i.tenant_id == ^tenant_id,
      left_join: fa in subquery(functional_amounts),
      on: fa.version_id == cv.id and fa.source_line_id == dl.line_key,
      where: dl.tenant_id == ^tenant_id,
      where: cv.latest == true,
      where: i.approval_status == ^:approved,
      where: not is_nil(i.document_date),
      where: i.document_date >= ^start_date and i.document_date <= ^end_date,
      select: %{
        id: dl.id,
        native_amount: dl.amount,
        functional_amount: fa.functional_amount,
        quantity: dl.quantity,
        currency: i.currency,
        product_name:
          fragment(
            """
            COALESCE(
              NULLIF(?->'product'->>'name', ''),
              NULLIF(?->'product'->>'description', ''),
              NULLIF(?->'product'->>'sku', ''),
              NULLIF(?, ''),
              'Uncategorized'
            )
            """,
            dl.dimensions,
            dl.dimensions,
            dl.dimensions,
            dl.description
          )
      }
    )
    |> Repo.all()
  end

  defp build_product_rows(lines) do
    lines_by_product = Enum.group_by(lines, & &1.product_name)

    total_revenue =
      Enum.reduce(lines, Decimal.new(0), fn line, acc ->
        Decimal.add(acc, line.report_amount)
      end)

    Enum.map(lines_by_product, fn {product_name, product_lines} ->
      revenue =
        Enum.reduce(product_lines, Decimal.new(0), fn line, acc ->
          Decimal.add(acc, line.report_amount)
        end)

      total_quantity =
        Enum.reduce(product_lines, Decimal.new(0), fn line, acc ->
          Decimal.add(acc, ensure_decimal(line.quantity))
        end)

      avg_unit_price =
        if Decimal.eq?(total_quantity, Decimal.new(0)) do
          revenue
        else
          Decimal.div(revenue, total_quantity)
        end

      pct_of_total =
        if Decimal.eq?(total_revenue, Decimal.new(0)) do
          0.0
        else
          Decimal.to_float(Decimal.mult(Decimal.div(revenue, total_revenue), 100))
        end

      %{
        product_name: product_name,
        line_count: length(product_lines),
        total_quantity: total_quantity,
        total_revenue: revenue,
        transaction_totals_by_currency:
          FunctionalAmounts.totals_by_currency(product_lines, :native_amount),
        avg_unit_price: avg_unit_price,
        pct_of_total: pct_of_total
      }
    end)
  end

  defp sort_rows(rows, sort_by, sort_dir) do
    Enum.sort_by(rows, &sort_key(&1, sort_by), sort_comparator(sort_dir))
  end

  defp sort_key(row, :product_name), do: String.downcase(row.product_name)
  defp sort_key(row, :line_count), do: row.line_count
  defp sort_key(row, :total_quantity), do: Decimal.to_float(row.total_quantity)
  defp sort_key(row, :total_revenue), do: Decimal.to_float(row.total_revenue)
  defp sort_key(row, :avg_unit_price), do: Decimal.to_float(row.avg_unit_price)
  defp sort_key(row, :pct_of_total), do: row.pct_of_total
  defp sort_key(row, _), do: Decimal.to_float(row.total_revenue)

  defp sort_comparator(:desc), do: :desc
  defp sort_comparator(_), do: :asc

  defp build_report(start_date, end_date, rows, sort_by, sort_dir, reporting_currency) do
    total_revenue =
      Enum.reduce(rows, Decimal.new(0), &Decimal.add(&1.total_revenue, &2))

    %{
      start_date: start_date,
      end_date: end_date,
      reporting_currency: reporting_currency,
      rows: rows,
      sort_by: sort_by,
      sort_dir: sort_dir,
      total_revenue: total_revenue,
      transaction_totals_by_currency:
        rows
        |> Enum.flat_map(fn row ->
          Enum.map(row.transaction_totals_by_currency, fn {currency, amount} ->
            %{currency: currency, native_amount: amount}
          end)
        end)
        |> FunctionalAmounts.totals_by_currency(:native_amount),
      product_count: length(rows)
    }
  end

  defp ensure_decimal(%Decimal{} = d), do: d
  defp ensure_decimal(nil), do: Decimal.new(0)
  defp ensure_decimal(other), do: Decimal.new(other)
end
