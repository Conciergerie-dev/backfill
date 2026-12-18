# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.Form1099 do
  @moduledoc """
  Cash-basis Form 1099 report generator.

  Aggregates completed bill payments and approved expenses by vendor for a
  calendar year. Vendor bills are deliberately excluded because they are accrual
  documents; 1099 reporting follows cash actually paid in the tax year.
  """

  import Ecto.Query

  alias Backfill.Ledger.Reports.{CurrencyGuard, FunctionalAmounts}
  alias Backfill.Repo
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.{Address, BillPayment, Expense, Vendor}
  alias Backfill.TenantContext

  @default_form_type "1099-NEC"
  @misc_form_type "1099-MISC"
  @reporting_currency "USD"
  @default_threshold Decimal.new("600.00")
  @zero Decimal.new("0")

  @doc """
  Generate a Form 1099 report for `tenant_id` and `year`.

  ## Options
    * `:sort_by` - `:vendor_name`, `:total`, `:nec_total`, or `:misc_total`
    * `:sort_dir` - `:asc` or `:desc`
    * `:threshold` - Decimal/string/number threshold override
    * `:include_below_threshold` - include informational below-threshold rows
  """
  def generate(tenant_id, year, opts \\ [])
      when is_binary(tenant_id) and is_integer(year) and year > 0 do
    sort_by = Keyword.get(opts, :sort_by, :vendor_name)
    sort_dir = Keyword.get(opts, :sort_dir, :asc)
    threshold = opts |> Keyword.get(:threshold, @default_threshold) |> ensure_decimal()
    include_below_threshold = Keyword.get(opts, :include_below_threshold, true)

    TenantContext.with(tenant_id, fn ->
      cash_rows = fetch_cash_rows(tenant_id, year)
      functional_currency = CurrencyGuard.functional_currency!(tenant_id)

      CurrencyGuard.ensure_only!(
        @reporting_currency,
        [functional_currency],
        "Form 1099 Report"
      )

      cash_rows =
        Enum.map(cash_rows, fn row ->
          Map.put(
            row,
            :report_amount,
            FunctionalAmounts.resolve!(row, @reporting_currency, "Form 1099 Report")
          )
        end)

      vendor_ids = cash_rows |> Enum.map(& &1.vendor_id) |> Enum.reject(&blank?/1) |> Enum.uniq()
      {vendors, addresses} = fetch_vendors_and_addresses(tenant_id, vendor_ids)

      all_rows =
        cash_rows
        |> build_vendor_rows(vendors, addresses, threshold)
        |> sort_rows(sort_by, sort_dir)

      rows =
        if include_below_threshold do
          all_rows
        else
          Enum.filter(all_rows, & &1.meets_threshold?)
        end

      build_report(
        tenant_id,
        year,
        rows,
        all_rows,
        threshold,
        sort_by,
        sort_dir,
        include_below_threshold
      )
    end)
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp fetch_cash_rows(tenant_id, year) do
    year_start = Date.new!(year, 1, 1)
    year_end = Date.new!(year, 12, 31)
    functional_amounts = FunctionalAmounts.by_version_query(tenant_id)

    bill_payment_rows =
      from(p in BillPayment,
        left_join: cv in CanonicalVersion,
        on: cv.document_id == p.id and cv.tenant_id == ^tenant_id and cv.latest == true,
        left_join: fa in subquery(functional_amounts),
        on: fa.version_id == cv.id,
        where: p.tenant_id == ^tenant_id,
        where: p.is_1099_eligible == true and p.status == ^:completed,
        where:
          not is_nil(p.payment_date) and p.payment_date >= ^year_start and
            p.payment_date <= ^year_end,
        select: %{
          source: "bill_payment",
          id: p.id,
          source_id: p.source_id,
          vendor_id: p.vendor_id,
          vendor_name: nil,
          document_number: p.payment_number,
          date: p.payment_date,
          native_amount: p.amount,
          functional_amount: fa.functional_amount,
          currency: p.currency,
          form_type: p.form_1099_type
        }
      )
      |> Repo.all()

    expense_rows =
      from(e in Expense,
        left_join: cv in CanonicalVersion,
        on: cv.document_id == e.id and cv.tenant_id == ^tenant_id and cv.latest == true,
        left_join: fa in subquery(functional_amounts),
        on: fa.version_id == cv.id,
        where: e.tenant_id == ^tenant_id,
        where: e.is_1099_eligible == true and e.approval_status == ^:approved,
        where:
          not is_nil(e.expense_date) and e.expense_date >= ^year_start and
            e.expense_date <= ^year_end,
        select: %{
          source: "expense",
          id: e.id,
          source_id: e.source_id,
          vendor_id: e.vendor_id,
          vendor_name: e.vendor_name,
          document_number: e.expense_number,
          date: e.expense_date,
          native_amount: coalesce(e.total_amount, e.amount),
          functional_amount: fa.functional_amount,
          currency: e.currency,
          form_type: e.form_1099_type
        }
      )
      |> Repo.all()

    bill_payment_rows ++ expense_rows
  end

  defp fetch_vendors_and_addresses(_tenant_id, []), do: {%{}, %{}}

  defp fetch_vendors_and_addresses(tenant_id, vendor_source_ids) do
    vendors =
      from(v in Vendor,
        where: v.tenant_id == ^tenant_id,
        where: v.source_id in ^vendor_source_ids,
        select: %{
          id: v.id,
          source_id: v.source_id,
          name: v.name,
          company_name: v.company_name,
          email: v.email,
          tax_ids: v.tax_ids,
          tax_id_number: v.tax_id_number,
          tax_id_type: v.tax_id_type,
          metadata: v.metadata
        }
      )
      |> Repo.all()

    vendor_record_ids = Enum.map(vendors, & &1.id)

    addresses =
      if vendor_record_ids == [] do
        %{}
      else
        from(a in Address,
          where: a.tenant_id == ^tenant_id,
          where: a.addressable_type == "vendor",
          where: a.addressable_id in ^vendor_record_ids,
          order_by: [desc: a.is_default_billing, desc: a.is_default_shipping, asc: a.inserted_at],
          select: %{
            addressable_id: a.addressable_id,
            addressee: a.addressee,
            attention: a.attention,
            line1: a.line1,
            line2: a.line2,
            line3: a.line3,
            city: a.city,
            state: a.state,
            postal_code: a.postal_code,
            country: a.country,
            country_code: a.country_code
          }
        )
        |> Repo.all()
        |> Enum.group_by(& &1.addressable_id)
        |> Map.new(fn {vendor_record_id, rows} -> {vendor_record_id, hd(rows)} end)
      end

    vendors_by_source_id =
      Map.new(vendors, fn vendor ->
        {vendor.source_id, vendor}
      end)

    addresses_by_source_id =
      Map.new(vendors, fn vendor ->
        {vendor.source_id, Map.get(addresses, vendor.id)}
      end)

    {vendors_by_source_id, addresses_by_source_id}
  end

  defp build_vendor_rows(cash_rows, vendors, addresses, threshold) do
    cash_rows
    |> Enum.map(&normalize_cash_row/1)
    |> Enum.group_by(& &1.vendor_id)
    |> Enum.map(fn {vendor_id, rows} ->
      vendor = Map.get(vendors, vendor_id)
      address = Map.get(addresses, vendor_id)
      form_totals = sum_form_totals(rows)
      nec_total = Map.get(form_totals, @default_form_type, @zero)
      misc_total = Map.get(form_totals, @misc_form_type, @zero)
      total = Enum.reduce(Map.values(form_totals), @zero, &Decimal.add(&1, &2))

      meets_threshold? =
        Enum.any?(form_totals, fn {_form, amount} -> threshold_met?(amount, threshold) end)

      tin = resolve_tin(vendor)
      recipient_name = recipient_name(vendor)
      has_w9? = w9_on_file?(vendor)

      exceptions =
        if meets_threshold? do
          exception_reasons(tin, recipient_name, address, has_w9?)
        else
          []
        end

      %{
        vendor_id: vendor_id,
        vendor_record_id: if(vendor, do: vendor.id),
        vendor_name: display_vendor_name(vendor, rows),
        vendor_email: if(vendor, do: vendor.email),
        recipient_name: recipient_name,
        recipient_address: address,
        tax_id_number: tin.number,
        tin: mask_tin(tin.number),
        tin_type: tin.type,
        tax_id_source: tin.source,
        has_w9?: has_w9?,
        form_totals: form_totals,
        nec_total: nec_total,
        misc_total: misc_total,
        total: total,
        transaction_totals_by_currency:
          FunctionalAmounts.totals_by_currency(rows, :native_amount),
        meets_threshold?: meets_threshold?,
        below_threshold?: not meets_threshold?,
        exceptions: exceptions,
        payments: Enum.sort_by(rows, & &1.date, Date)
      }
    end)
  end

  defp normalize_cash_row(row) do
    %{
      source: source_atom(row.source),
      source_id: row.source_id,
      id: row.id,
      vendor_id: if(blank?(row.vendor_id), do: "unassigned", else: row.vendor_id),
      vendor_name: row.vendor_name,
      document_number: row.document_number,
      date: row.date,
      amount: row.report_amount,
      native_amount: row.native_amount,
      currency: row.currency,
      form_type: normalize_form_type(row.form_type)
    }
  end

  defp source_atom("bill_payment"), do: :bill_payment
  defp source_atom("expense"), do: :expense

  defp normalize_form_type(nil), do: @default_form_type
  defp normalize_form_type(""), do: @default_form_type

  defp normalize_form_type(form_type) when is_binary(form_type) do
    normalized = form_type |> String.trim() |> String.upcase()

    cond do
      normalized in ["NEC", "1099-NEC"] -> @default_form_type
      normalized in ["MISC", "1099-MISC"] -> @misc_form_type
      String.contains?(normalized, "MISC") -> @misc_form_type
      String.contains?(normalized, "NEC") -> @default_form_type
      true -> @default_form_type
    end
  end

  defp normalize_form_type(_), do: @default_form_type

  defp sum_form_totals(rows) do
    Enum.reduce(rows, %{}, fn row, acc ->
      Map.update(acc, row.form_type, row.amount, &Decimal.add(&1, row.amount))
    end)
  end

  defp resolve_tin(nil), do: %{number: nil, type: nil, source: nil}

  defp resolve_tin(vendor) do
    structured_number = normalize_tax_id_number(vendor.tax_id_number)
    structured_type = normalize_tax_id_type(vendor.tax_id_type)

    cond do
      structured_number && structured_type ->
        %{number: structured_number, type: structured_type, source: :structured}

      structured_number ->
        %{number: structured_number, type: nil, source: :structured}

      true ->
        vendor.tax_ids
        |> List.wrap()
        |> Enum.map(&tin_from_tax_id/1)
        |> Enum.find(& &1.number)
        |> case do
          nil -> %{number: nil, type: nil, source: nil}
          tin -> tin
        end
    end
  end

  defp tin_from_tax_id(tax_id) when is_map(tax_id) do
    type_text = fetch_tax_id_value(tax_id, "type")
    value = fetch_tax_id_value(tax_id, "value") || fetch_tax_id_value(tax_id, "number")
    number = normalize_tax_id_number(value)

    %{
      number: number,
      type: normalize_tax_id_type(type_text) || infer_tax_id_type(value),
      source: :tax_ids
    }
  end

  defp tin_from_tax_id(_), do: %{number: nil, type: nil, source: nil}

  defp fetch_tax_id_value(map, key) do
    Map.get(map, key) || Map.get(map, String.to_existing_atom(key))
  rescue
    ArgumentError -> Map.get(map, key)
  end

  defp normalize_tax_id_number(nil), do: nil

  defp normalize_tax_id_number(value) when is_binary(value) do
    digits = String.replace(value, ~r/\D/, "")
    if digits == "", do: nil, else: digits
  end

  defp normalize_tax_id_number(_), do: nil

  defp normalize_tax_id_type(type) when type in [:ssn, :ein], do: type

  defp normalize_tax_id_type(type) when is_binary(type) do
    case String.downcase(type) do
      "ssn" -> :ssn
      "ein" -> :ein
      _ -> nil
    end
  end

  defp normalize_tax_id_type(_), do: nil

  defp infer_tax_id_type(value) when is_binary(value) do
    cond do
      Regex.match?(~r/^\d{2}-\d{7}$/, value) -> :ein
      Regex.match?(~r/^\d{3}-\d{2}-\d{4}$/, value) -> :ssn
      true -> nil
    end
  end

  defp infer_tax_id_type(_), do: nil

  defp mask_tin(nil), do: nil

  defp mask_tin(number) when is_binary(number) do
    case String.length(number) do
      length when length >= 4 -> "**-***" <> String.slice(number, -4, 4)
      _ -> "**-***"
    end
  end

  defp recipient_name(nil), do: nil

  defp recipient_name(vendor) do
    cond do
      present?(vendor.company_name) -> vendor.company_name
      present?(vendor.name) -> vendor.name
      true -> nil
    end
  end

  defp display_vendor_name(nil, rows) do
    rows
    |> Enum.map(& &1.vendor_name)
    |> Enum.find(&present?/1)
    |> case do
      nil -> "Unmatched vendor"
      name -> name
    end
  end

  defp display_vendor_name(vendor, _rows), do: recipient_name(vendor) || "Unnamed vendor"

  defp w9_on_file?(nil), do: false

  defp w9_on_file?(vendor) do
    metadata = vendor.metadata || %{}

    metadata
    |> then(fn data ->
      Map.get(data, "w9_on_file") ||
        Map.get(data, :w9_on_file) ||
        Map.get(data, "has_w9") ||
        Map.get(data, :has_w9)
    end)
    |> truthy?()
  end

  defp truthy?(value) when value in [true, "true", "yes", "y", "1", 1], do: true
  defp truthy?(_), do: false

  defp exception_reasons(tin, recipient_name, address, has_w9?) do
    []
    |> maybe_add_exception(:missing_recipient_name, not present?(recipient_name))
    |> maybe_add_exception(:missing_tin, is_nil(tin.number))
    |> maybe_add_exception(:ambiguous_tin_type, present?(tin.number) and is_nil(tin.type))
    |> maybe_add_exception(:missing_address, not address_present?(address))
    |> maybe_add_exception(:missing_w9, not has_w9?)
    |> Enum.reverse()
  end

  defp maybe_add_exception(reasons, reason, true), do: [reason | reasons]
  defp maybe_add_exception(reasons, _reason, false), do: reasons

  defp address_present?(nil), do: false

  defp address_present?(address) do
    Enum.any?(
      [:line1, :city, :state, :postal_code, :country, :country_code],
      fn field -> present?(Map.get(address, field)) end
    )
  end

  defp sort_rows(rows, sort_by, sort_dir) do
    Enum.sort_by(rows, &sort_key(&1, sort_by), sort_comparator(sort_dir))
  end

  defp sort_key(row, :total), do: Decimal.to_float(row.total)
  defp sort_key(row, :nec_total), do: Decimal.to_float(row.nec_total)
  defp sort_key(row, :misc_total), do: Decimal.to_float(row.misc_total)
  defp sort_key(row, _), do: row.vendor_name |> to_string() |> String.downcase()

  defp sort_comparator(:desc), do: :desc
  defp sort_comparator(_), do: :asc

  defp build_report(
         tenant_id,
         year,
         rows,
         all_rows,
         threshold,
         sort_by,
         sort_dir,
         include_below_threshold
       ) do
    exceptions = Enum.filter(rows, &(&1.exceptions != []))

    %{
      tenant_id: tenant_id,
      reporting_currency: @reporting_currency,
      year: year,
      start_date: Date.new!(year, 1, 1),
      end_date: Date.new!(year, 12, 31),
      threshold: threshold,
      include_below_threshold: include_below_threshold,
      rows: rows,
      totals: totals(rows, all_rows),
      transaction_totals_by_currency:
        rows
        |> Enum.flat_map(fn row ->
          Enum.map(row.transaction_totals_by_currency, fn {currency, amount} ->
            %{currency: currency, native_amount: amount}
          end)
        end)
        |> FunctionalAmounts.totals_by_currency(:native_amount),
      exceptions: exceptions,
      sort_by: sort_by,
      sort_dir: sort_dir
    }
  end

  defp totals(rows, all_rows) do
    nec_total = Enum.reduce(rows, @zero, &Decimal.add(&1.nec_total, &2))
    misc_total = Enum.reduce(rows, @zero, &Decimal.add(&1.misc_total, &2))
    grand_total = Enum.reduce(rows, @zero, &Decimal.add(&1.total, &2))
    filable_vendor_count = Enum.count(all_rows, & &1.meets_threshold?)
    below_threshold_count = Enum.count(all_rows, & &1.below_threshold?)

    %{
      nec: nec_total,
      misc: misc_total,
      grand: grand_total,
      filable_vendor_count: filable_vendor_count,
      below_threshold_count: below_threshold_count,
      exception_count: Enum.count(all_rows, &(&1.exceptions != [])),
      vendor_count: length(rows)
    }
  end

  defp threshold_met?(amount, threshold) do
    amount
    |> ensure_decimal()
    |> Decimal.compare(threshold)
    |> Kernel.!=(:lt)
  end

  defp ensure_decimal(%Decimal{} = d), do: d
  defp ensure_decimal(nil), do: @zero
  defp ensure_decimal(other), do: Decimal.new(other)

  defp present?(value), do: not blank?(value)
  defp blank?(nil), do: true
  defp blank?(""), do: true
  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(_), do: false
end
