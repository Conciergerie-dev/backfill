# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.SalesTaxLiability do
  @moduledoc """
  Sales Tax Liability report generator.

  Groups posted tax-slot journal entry lines by jurisdiction and agency for a
  date range. The report resolves the tenant's tax slot to an account ID and
  never filters by account code.
  """

  import Ecto.Query

  alias Backfill.Ledger.CurrencyResolution
  alias Backfill.Policies.Config
  alias Backfill.Repo
  alias Backfill.Resources.Finance.{JournalEntry, JournalEntryLine}
  alias Backfill.TenantContext

  @doc """
  Generate a Sales Tax Liability report for the given period.

  Options:
    * `:sort_by` - `:jurisdiction`, `:agency`, `:taxable_sales`, or `:tax_collected`
    * `:sort_dir` - `:asc` or `:desc`
  """
  def generate(tenant_id, %Date{} = start_date, %Date{} = end_date, opts \\ [])
      when is_binary(tenant_id) do
    sort_by = Keyword.get(opts, :sort_by, :jurisdiction)
    sort_dir = Keyword.get(opts, :sort_dir, :asc)

    TenantContext.with(tenant_id, fn ->
      CurrencyResolution.ensure_resolved!(tenant_id, start_date, end_date)

      rows =
        case tax_account_id(tenant_id) do
          nil ->
            []

          account_id ->
            tenant_id
            |> fetch_tax_lines(account_id, start_date, end_date)
            |> build_rows()
            |> sort_rows(sort_by, sort_dir)
        end

      build_report(tenant_id, start_date, end_date, rows, sort_by, sort_dir)
    end)
  end

  defp tax_account_id(tenant_id) do
    tenant_id
    |> Config.get_slot_assignments_with_ids()
    |> get_in(["tax", :id])
  end

  defp fetch_tax_lines(tenant_id, account_id, start_date, end_date) do
    from(l in JournalEntryLine,
      join: e in JournalEntry,
      on: e.id == l.journal_entry_id and e.tenant_id == ^tenant_id,
      where: l.tenant_id == ^tenant_id,
      where: l.account_id == ^account_id,
      where: e.status == ^:posted,
      where: e.entry_date >= ^start_date and e.entry_date <= ^end_date,
      select: %{
        source_version_id: l.source_version_id,
        debit_amount: l.functional_debit_amount,
        credit_amount: l.functional_credit_amount,
        dimensions: l.dimensions,
        metadata: l.metadata
      }
    )
    |> Repo.all()
  end

  defp build_rows(lines) do
    lines
    |> Enum.group_by(fn line -> {line_jurisdiction(line), line_agency(line)} end)
    |> Enum.map(fn {{jurisdiction, agency}, group} ->
      taxable_values = Enum.map(group, &taxable_amount/1)
      taxable_sales = sum_nullable_decimals(taxable_values)

      tax_collected =
        Enum.reduce(group, Decimal.new(0), fn line, acc ->
          credit = ensure_decimal(line.credit_amount)
          debit = ensure_decimal(line.debit_amount)

          acc
          |> Decimal.add(credit)
          |> Decimal.sub(debit)
        end)

      %{
        jurisdiction: jurisdiction,
        agency: agency,
        taxable_sales: taxable_sales,
        tax_collected: tax_collected,
        document_count: document_count(group)
      }
    end)
  end

  defp line_jurisdiction(line) do
    first_present([
      map_value(line.metadata, "jurisdiction"),
      map_value(line.dimensions, "jurisdiction")
    ]) || "Unassigned"
  end

  defp line_agency(line) do
    first_present([
      map_value(line.metadata, "agency"),
      map_value(line.dimensions, "agency")
    ]) || "Unassigned"
  end

  defp taxable_amount(line) do
    line.metadata
    |> map_value("taxable_amount")
    |> decimal_or_nil()
  end

  defp sum_nullable_decimals([]), do: Decimal.new(0)

  defp sum_nullable_decimals(values) do
    if Enum.any?(values, &is_nil/1) do
      nil
    else
      Enum.reduce(values, Decimal.new(0), &Decimal.add/2)
    end
  end

  defp document_count(group) do
    group
    |> Enum.map(& &1.source_version_id)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> length()
  end

  defp sort_rows(rows, sort_by, sort_dir) do
    Enum.sort_by(rows, &sort_key(&1, sort_by), sort_comparator(sort_dir))
  end

  defp sort_key(row, :agency), do: String.downcase(row.agency)
  defp sort_key(row, :taxable_sales), do: decimal_sort_value(row.taxable_sales)
  defp sort_key(row, :tax_collected), do: Decimal.to_float(row.tax_collected)
  defp sort_key(row, _), do: String.downcase(row.jurisdiction)

  defp sort_comparator(:desc), do: :desc
  defp sort_comparator(_), do: :asc

  defp build_report(tenant_id, start_date, end_date, rows, sort_by, sort_dir) do
    total_tax_collected =
      Enum.reduce(rows, Decimal.new(0), &Decimal.add(&1.tax_collected, &2))

    total_taxable_sales =
      rows
      |> Enum.map(& &1.taxable_sales)
      |> sum_nullable_decimals()

    %{
      tenant_id: tenant_id,
      start_date: start_date,
      end_date: end_date,
      rows: rows,
      sort_by: sort_by,
      sort_dir: sort_dir,
      total_taxable_sales: total_taxable_sales,
      total_tax_collected: total_tax_collected,
      group_count: length(rows)
    }
  end

  defp first_present(values) do
    Enum.find(values, fn
      value when is_binary(value) -> String.trim(value) != ""
      nil -> false
      _ -> true
    end)
  end

  defp map_value(map, key) when is_map(map), do: Map.get(map, key)
  defp map_value(_, _), do: nil

  defp decimal_or_nil(nil), do: nil
  defp decimal_or_nil(%Decimal{} = decimal), do: decimal

  defp decimal_or_nil(value) when is_binary(value) do
    case Decimal.parse(value) do
      {decimal, ""} -> decimal
      _ -> nil
    end
  end

  defp decimal_or_nil(value) when is_integer(value), do: Decimal.new(value)
  defp decimal_or_nil(value) when is_float(value), do: Decimal.from_float(value)
  defp decimal_or_nil(_), do: nil

  defp ensure_decimal(%Decimal{} = decimal), do: decimal
  defp ensure_decimal(nil), do: Decimal.new(0)
  defp ensure_decimal(other), do: Decimal.new(other)

  defp decimal_sort_value(nil), do: -1.0
  defp decimal_sort_value(%Decimal{} = decimal), do: Decimal.to_float(decimal)
end
