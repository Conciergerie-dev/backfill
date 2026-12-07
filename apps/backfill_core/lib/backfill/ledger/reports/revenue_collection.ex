# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.RevenueCollection do
  @moduledoc """
  Revenue Collection Report generator.

  Compares invoices due in a date range (expected revenue) against payments
  received in that range (received revenue), grouped by customer, with
  collection metrics (avg days to pay, on-time %).
  """

  import Ecto.Query

  alias Backfill.Ledger.Reports.{CurrencyGuard, FunctionalAmounts}
  alias Backfill.Repo
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.{Customer, Invoice, Payment}
  alias Backfill.TenantContext

  @payment_statuses ["succeeded", "paid", "completed"]

  @doc """
  Generate a revenue collection report for the given date range.

  ## Options
    * `:sort_by` - Column to sort by (default: `:total_invoiced`)
    * `:sort_dir` - Sort direction, `:asc` or `:desc` (default: `:desc`)
  """
  def generate(tenant_id, %Date{} = start_date, %Date{} = end_date, opts \\ [])
      when is_binary(tenant_id) do
    sort_by = Keyword.get(opts, :sort_by, :total_invoiced)
    sort_dir = Keyword.get(opts, :sort_dir, :desc)

    TenantContext.with(tenant_id, fn ->
      invoices = fetch_invoices(tenant_id, start_date, end_date)
      payments = fetch_payments(tenant_id, start_date, end_date)
      payment_invoice_links = fetch_payment_invoice_links(tenant_id, start_date, end_date)
      reporting_currency = CurrencyGuard.functional_currency!(tenant_id)

      invoices =
        Enum.map(invoices, fn invoice ->
          Map.put(
            invoice,
            :report_amount,
            FunctionalAmounts.resolve!(invoice, reporting_currency, "Revenue Collection Report")
          )
        end)

      payments =
        Enum.map(payments, fn payment ->
          Map.put(
            payment,
            :report_amount,
            FunctionalAmounts.resolve!(payment, reporting_currency, "Revenue Collection Report")
          )
        end)

      rows = build_customer_rows(invoices, payments, payment_invoice_links)
      sorted_rows = sort_rows(rows, sort_by, sort_dir)

      build_report(
        tenant_id,
        start_date,
        end_date,
        sorted_rows,
        sort_by,
        sort_dir,
        reporting_currency
      )
    end)
  end

  # Query 1: Invoices due in period, joined to Customer on customer.id = invoice.customer_id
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
      where: not is_nil(i.effective_date),
      where: i.effective_date >= ^start_date and i.effective_date <= ^end_date,
      select: %{
        id: i.id,
        source_id: i.source_id,
        document_number: i.document_number,
        effective_date: i.effective_date,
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

  # Query 2: Payments received in period, joined to Customer.
  # payment.customer_id is now a UUID foreign key, so we join directly on c.id.
  defp fetch_payments(tenant_id, start_date, end_date) do
    start_dt = DateTime.new!(start_date, ~T[00:00:00])
    end_dt = DateTime.new!(end_date, ~T[23:59:59.999999])
    functional_amounts = FunctionalAmounts.by_version_query(tenant_id)

    from(p in Payment,
      left_join: c in Customer,
      on: c.id == p.customer_id and c.tenant_id == ^tenant_id,
      left_join: cv in CanonicalVersion,
      on: cv.document_id == p.id and cv.tenant_id == ^tenant_id and cv.latest == true,
      left_join: fa in subquery(functional_amounts),
      on: fa.version_id == cv.id,
      where: p.tenant_id == ^tenant_id,
      where: p.status in ^@payment_statuses,
      where: p.occurred_at >= ^start_dt and p.occurred_at <= ^end_dt,
      select: %{
        id: p.id,
        native_amount: p.amount,
        functional_amount: fa.functional_amount,
        currency: p.currency,
        occurred_at: p.occurred_at,
        customer_id: p.customer_id,
        invoice_id: p.invoice_id,
        customer_uuid: c.id,
        customer_name: c.name,
        customer_email: c.email
      }
    )
    |> Repo.all()
  end

  # Query 3: Payment-invoice links for days-to-pay and on-time % calculation
  defp fetch_payment_invoice_links(tenant_id, start_date, end_date) do
    start_dt = DateTime.new!(start_date, ~T[00:00:00])
    end_dt = DateTime.new!(end_date, ~T[23:59:59.999999])

    from(p in Payment,
      inner_join: i in Invoice,
      on: i.source_id == p.invoice_id and i.tenant_id == ^tenant_id,
      left_join: c in Customer,
      on: c.id == i.customer_id and c.tenant_id == ^tenant_id,
      where: p.tenant_id == ^tenant_id,
      where: p.status in ^@payment_statuses,
      where: p.occurred_at >= ^start_dt and p.occurred_at <= ^end_dt,
      where: not is_nil(p.invoice_id),
      select: %{
        payment_id: p.id,
        invoice_id: i.id,
        occurred_at: p.occurred_at,
        effective_date: i.effective_date,
        customer_uuid: c.id
      }
    )
    |> Repo.all()
  end

  defp build_customer_rows(invoices, payments, links) do
    # Group invoices by customer UUID
    invoices_by_customer =
      Enum.group_by(invoices, fn inv -> inv.customer_uuid end)

    # Group payments by customer UUID
    payments_by_customer =
      Enum.group_by(payments, fn pay -> pay.customer_uuid end)

    # Group links by customer UUID
    links_by_customer =
      Enum.group_by(links, fn link -> link.customer_uuid end)

    # Collect all customer UUIDs from both invoices and payments
    all_customer_ids =
      MapSet.new(Map.keys(invoices_by_customer))
      |> MapSet.union(MapSet.new(Map.keys(payments_by_customer)))

    Enum.map(all_customer_ids, fn customer_uuid ->
      cust_invoices = Map.get(invoices_by_customer, customer_uuid, [])
      cust_payments = Map.get(payments_by_customer, customer_uuid, [])
      cust_links = Map.get(links_by_customer, customer_uuid, [])

      # Determine customer info
      {customer_name, customer_email} = resolve_customer_info(cust_invoices, cust_payments)

      total_invoiced =
        Enum.reduce(cust_invoices, Decimal.new(0), fn inv, acc ->
          Decimal.add(acc, inv.report_amount)
        end)

      total_received =
        Enum.reduce(cust_payments, Decimal.new(0), fn pay, acc ->
          Decimal.add(acc, pay.report_amount)
        end)

      outstanding = Decimal.sub(total_invoiced, total_received)

      collection_rate =
        if Decimal.eq?(total_invoiced, Decimal.new(0)) do
          0.0
        else
          Decimal.to_float(Decimal.mult(Decimal.div(total_received, total_invoiced), 100))
        end

      {avg_days, on_time_pct} = compute_collection_metrics(cust_links)

      %{
        customer_id: customer_uuid,
        customer_name: customer_name,
        customer_email: customer_email,
        total_invoiced: total_invoiced,
        total_received: total_received,
        outstanding: outstanding,
        invoiced_by_currency: FunctionalAmounts.totals_by_currency(cust_invoices, :native_amount),
        received_by_currency: FunctionalAmounts.totals_by_currency(cust_payments, :native_amount),
        collection_rate: collection_rate,
        avg_days_to_pay: avg_days,
        on_time_pct: on_time_pct,
        invoice_count: length(cust_invoices),
        payment_count: length(cust_payments)
      }
    end)
  end

  defp resolve_customer_info(invoices, payments) do
    cond do
      invoices != [] ->
        first = hd(invoices)
        {first.customer_name || "Unassigned", first.customer_email}

      payments != [] ->
        first = hd(payments)
        {first.customer_name || "Unassigned", first.customer_email}

      true ->
        {"Unassigned", nil}
    end
  end

  defp compute_collection_metrics([]), do: {nil, nil}

  defp compute_collection_metrics(links) do
    days_list =
      Enum.map(links, fn link ->
        case {link.occurred_at, link.effective_date} do
          {%DateTime{} = occurred, %Date{} = effective} ->
            payment_date = DateTime.to_date(occurred)
            max(Date.diff(payment_date, effective), 0)

          _ ->
            0
        end
      end)

    avg_days = Enum.sum(days_list) / length(days_list)

    on_time_count =
      Enum.count(links, fn link ->
        case {link.occurred_at, link.effective_date} do
          {%DateTime{} = occurred, %Date{} = effective} ->
            payment_date = DateTime.to_date(occurred)
            Date.compare(payment_date, effective) != :gt

          _ ->
            true
        end
      end)

    on_time_pct = on_time_count / length(links) * 100.0

    {avg_days, on_time_pct}
  end

  defp sort_rows(rows, sort_by, sort_dir) do
    Enum.sort_by(rows, &sort_key(&1, sort_by), sort_comparator(sort_dir))
  end

  defp sort_key(row, :customer_name), do: String.downcase(row.customer_name)
  defp sort_key(row, :total_invoiced), do: Decimal.to_float(row.total_invoiced)
  defp sort_key(row, :total_received), do: Decimal.to_float(row.total_received)
  defp sort_key(row, :outstanding), do: Decimal.to_float(row.outstanding)
  defp sort_key(row, :collection_rate), do: row.collection_rate
  defp sort_key(row, :avg_days_to_pay), do: row.avg_days_to_pay || -1.0
  defp sort_key(row, :on_time_pct), do: row.on_time_pct || -1.0
  defp sort_key(row, _), do: Decimal.to_float(row.total_invoiced)

  defp sort_comparator(:desc), do: :desc
  defp sort_comparator(_), do: :asc

  defp build_report(
         tenant_id,
         start_date,
         end_date,
         rows,
         sort_by,
         sort_dir,
         reporting_currency
       ) do
    zero = Decimal.new(0)

    total_expected = Enum.reduce(rows, zero, &Decimal.add(&1.total_invoiced, &2))
    total_received = Enum.reduce(rows, zero, &Decimal.add(&1.total_received, &2))
    total_outstanding = Decimal.sub(total_expected, total_received)

    collection_rate =
      if Decimal.eq?(total_expected, zero) do
        0.0
      else
        Decimal.to_float(Decimal.mult(Decimal.div(total_received, total_expected), 100))
      end

    # Aggregate days-to-pay and on-time across all rows that have data
    rows_with_metrics = Enum.filter(rows, &(&1.avg_days_to_pay != nil))

    avg_days_to_pay =
      if rows_with_metrics == [] do
        0.0
      else
        total_days = Enum.reduce(rows_with_metrics, 0.0, &(&1.avg_days_to_pay + &2))
        total_days / length(rows_with_metrics)
      end

    on_time_pct =
      if rows_with_metrics == [] do
        0.0
      else
        total_pct = Enum.reduce(rows_with_metrics, 0.0, &(&1.on_time_pct + &2))
        total_pct / length(rows_with_metrics)
      end

    %{
      tenant_id: tenant_id,
      reporting_currency: reporting_currency,
      start_date: start_date,
      end_date: end_date,
      rows: rows,
      sort_by: sort_by,
      sort_dir: sort_dir,
      total_expected: total_expected,
      total_received: total_received,
      total_outstanding: total_outstanding,
      expected_by_currency:
        rows
        |> Enum.flat_map(fn row ->
          Enum.map(row.invoiced_by_currency, fn {currency, amount} ->
            %{currency: currency, native_amount: amount}
          end)
        end)
        |> FunctionalAmounts.totals_by_currency(:native_amount),
      received_by_currency:
        rows
        |> Enum.flat_map(fn row ->
          Enum.map(row.received_by_currency, fn {currency, amount} ->
            %{currency: currency, native_amount: amount}
          end)
        end)
        |> FunctionalAmounts.totals_by_currency(:native_amount),
      collection_rate: collection_rate,
      avg_days_to_pay: avg_days_to_pay,
      on_time_pct: on_time_pct,
      customer_count: length(rows),
      invoice_count: Enum.reduce(rows, 0, &(&1.invoice_count + &2)),
      payment_count: Enum.reduce(rows, 0, &(&1.payment_count + &2))
    }
  end
end
