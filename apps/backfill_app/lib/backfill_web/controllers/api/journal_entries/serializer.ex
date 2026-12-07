# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.JournalEntries.Serializer do
  @moduledoc false

  def serialize(entry) do
    %{
      "id" => entry.id,
      "object" => "journal_entry",
      "data" => %{
        "currency_contract_version" => 1,
        "legacy_amount_semantics" => "source_amounts_compatibility",
        "entry_date" => entry.entry_date && Date.to_iso8601(entry.entry_date),
        "entry_number" => entry.entry_number,
        "memo" => entry.memo,
        "status" => to_string(entry.status),
        "posted_at" => entry.posted_at && DateTime.to_iso8601(entry.posted_at),
        "currency" => entry.currency,
        "functional_currency" => entry.functional_currency,
        "primary_transaction_currency" => entry.primary_transaction_currency,
        "rate_date" => entry.rate_date && Date.to_iso8601(entry.rate_date),
        "rate_provenance" => entry.rate_provenance,
        "currency_schema_version" => entry.currency_schema_version,
        "currency_conversion_status" =>
          entry.currency_conversion_status && to_string(entry.currency_conversion_status),
        "lines" => Enum.map(entry.lines || [], &serialize_line/1),
        "totals" => calculate_legacy_totals(entry.lines),
        "transaction_totals" => calculate_transaction_totals(entry.lines),
        "functional_totals" => calculate_functional_totals(entry),
        "created_at" => format_datetime(entry.inserted_at),
        "updated_at" => format_datetime(entry.updated_at)
      }
    }
  end

  defp serialize_line(line) do
    account_name = if match?(%{name: _name}, line.account), do: line.account.name

    %{
      id: line.id,
      line_ref: line.source_line_id || "journal-line:#{line.id}",
      line_number: line.line_number,
      account_id: line.account_id,
      account_code: line.account_code,
      account_name: account_name,
      debit_amount: decimal_string(line.debit_amount),
      credit_amount: decimal_string(line.credit_amount),
      transaction_currency: line.transaction_currency,
      transaction_debit_amount: decimal_string(line.transaction_debit_amount),
      transaction_credit_amount: decimal_string(line.transaction_credit_amount),
      functional_currency: line.functional_currency,
      functional_debit_amount: decimal_string(line.functional_debit_amount),
      functional_credit_amount: decimal_string(line.functional_credit_amount),
      exchange_rate: decimal_string(line.exchange_rate),
      exchange_rate_date: line.exchange_rate_date && Date.to_iso8601(line.exchange_rate_date),
      exchange_rate_source: line.exchange_rate_source,
      exchange_rate_metadata: line.exchange_rate_metadata,
      valuation_basis: line.valuation_basis && to_string(line.valuation_basis),
      class_id: line.class_id,
      location_id: line.location_id,
      dimensions: line.dimensions || %{},
      memo: line.memo
    }
  end

  defp calculate_legacy_totals(lines) do
    calculate_amount_totals(lines || [], :debit_amount, :credit_amount)
  end

  defp calculate_transaction_totals(nil), do: []

  defp calculate_transaction_totals(lines) do
    lines
    |> Enum.group_by(& &1.transaction_currency)
    |> Enum.reject(fn {currency, _lines} -> is_nil(currency) end)
    |> Enum.map(fn {currency, currency_lines} ->
      currency_lines
      |> calculate_amount_totals(:transaction_debit_amount, :transaction_credit_amount)
      |> Map.put(:currency, currency)
    end)
    |> Enum.sort_by(& &1.currency)
  end

  defp calculate_functional_totals(%{currency_conversion_status: status} = entry)
       when status in [:complete, :not_required] do
    lines = entry.lines

    lines
    |> Kernel.||([])
    |> calculate_amount_totals(:functional_debit_amount, :functional_credit_amount)
    |> Map.put(:currency, entry.functional_currency)
  end

  defp calculate_functional_totals(entry) do
    %{
      currency: entry.functional_currency,
      debits: nil,
      credits: nil,
      balanced: nil,
      available: false,
      reason: to_string(entry.currency_conversion_status || :unclassified)
    }
  end

  defp calculate_amount_totals(lines, debit_field, credit_field) do
    {debits, credits} =
      Enum.reduce(lines, {Decimal.new(0), Decimal.new(0)}, fn line, {debits, credits} ->
        {
          Decimal.add(debits, Map.get(line, debit_field) || Decimal.new(0)),
          Decimal.add(credits, Map.get(line, credit_field) || Decimal.new(0))
        }
      end)

    %{
      debits: Decimal.to_string(debits),
      credits: Decimal.to_string(credits),
      balanced: Decimal.eq?(debits, credits)
    }
  end

  defp decimal_string(nil), do: nil
  defp decimal_string(value), do: Decimal.to_string(value)

  defp format_datetime(nil), do: nil
  defp format_datetime(%DateTime{} = datetime), do: DateTime.to_iso8601(datetime)
  defp format_datetime(%NaiveDateTime{} = datetime), do: NaiveDateTime.to_iso8601(datetime)
end
