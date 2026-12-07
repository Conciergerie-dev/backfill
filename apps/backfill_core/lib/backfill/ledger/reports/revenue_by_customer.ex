# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.RevenueByCustomer do
  @moduledoc """
  Revenue by Customer Report generator.

  Groups invoices in a date range by customer, showing total revenue,
  invoice count, and percentage of total per customer.
  """

  import Ecto.Query

  alias Backfill.Ledger.Reports.{CurrencyGuard, FunctionalAmounts}
  alias Backfill.Repo
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.{Customer, Invoice}
  alias Backfill.TenantContext

  @doc """
  Generate a revenue by customer report for the given date range.

  ## Options
    * `:sort_by` - Column to sort by (default: `:total_revenue`)
    * `:sort_dir` - Sort direction, `:asc` or `:desc` (default: `:desc`)
  """
  def generate(tenant_id, %Date{} = start_date, %Date{} = end_date, opts \\ [])
      when is_binary(tenant_id) do
    sort_by = Keyword.get(opts, :sort_by, :total_revenue)
    sort_dir = Keyword.get(opts, :sort_dir, :desc)

    TenantContext.with(tenant_id, fn ->
      invoices = fetch_invoices(tenant_id, start_date, end_date)
      reporting_currency = CurrencyGuard.functional_currency!(tenant_id)

      invoices =
        Enum.map(invoices, fn invoice ->
          Map.put(
            invoice,
            :report_amount,
            FunctionalAmounts.resolve!(
              invoice,
              reporting_currency,
              "Revenue by Customer Report"
            )
          )
        end)

      rows = build_customer_rows(invoices)
      sorted_rows = sort_rows(rows, sort_by, sort_dir)
      build_report(start_date, end_date, sorted_rows, sort_by, sort_dir, reporting_currency)
    end)
  end

  defp fetch_invoices(tenant_id, start_date, end_date) do
    functional_amounts = FunctionalAmounts.by_version_query(tenant_id)

    from(i in Invoice,
      left_join: c in Customer,
      on: c.id == i.customer_id and c.tenant_id == ^tenant_id,
      left_join: cv in CanonicalVersion,
      on: cv.document_id == i.id and cv.tenant_id == ^tenant_id and cv.latest == true,
      left_join: fa in subquery(functional_amounts),
      on: fa.version_id == cv.id,
      where: i.tenant_id == ^tenant_id,
      where: i.approval_status == ^:approved,
      where: not is_nil(i.document_date),
      where: i.document_date >= ^start_date and i.document_date <= ^end_date,
      select: %{
        id: i.id,
        native_amount: i.total_amount,
        functional_amount: fa.functional_amount,
        currency: i.currency,
        customer_id: i.customer_id,
        customer_uuid: c.id,
        customer_name: c.name,
        customer_email: c.email
      }
    )
    |> Repo.all()
  end

  defp build_customer_rows(invoices) do
    invoices_by_customer = Enum.group_by(invoices, & &1.customer_uuid)

    total_revenue =
      Enum.reduce(invoices, Decimal.new(0), fn inv, acc ->
        Decimal.add(acc, inv.report_amount)
      end)

    Enum.map(invoices_by_customer, fn {customer_uuid, cust_invoices} ->
      {customer_name, customer_email} = resolve_customer_info(cust_invoices)

      revenue =
        Enum.reduce(cust_invoices, Decimal.new(0), fn inv, acc ->
          Decimal.add(acc, inv.report_amount)
        end)

      pct_of_total =
        if Decimal.eq?(total_revenue, Decimal.new(0)) do
          0.0
        else
          Decimal.to_float(Decimal.mult(Decimal.div(revenue, total_revenue), 100))
        end

      %{
        customer_id: customer_uuid,
        customer_name: customer_name,
        customer_email: customer_email,
        invoice_count: length(cust_invoices),
        total_revenue: revenue,
        transaction_totals_by_currency:
          FunctionalAmounts.totals_by_currency(cust_invoices, :native_amount),
        pct_of_total: pct_of_total
      }
    end)
  end

  defp resolve_customer_info([first | _]) do
    {first.customer_name || "Unassigned", first.customer_email}
  end

  defp resolve_customer_info([]), do: {"Unassigned", nil}

  defp sort_rows(rows, sort_by, sort_dir) do
    Enum.sort_by(rows, &sort_key(&1, sort_by), sort_comparator(sort_dir))
  end

  defp sort_key(row, :customer_name), do: String.downcase(row.customer_name)
  defp sort_key(row, :invoice_count), do: row.invoice_count
  defp sort_key(row, :total_revenue), do: Decimal.to_float(row.total_revenue)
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
      customer_count: length(rows)
    }
  end
end
