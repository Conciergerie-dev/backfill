# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.BankTransactions.Projection do
  @moduledoc false

  def transaction(txn) do
    %{
      "id" => txn.id,
      "object" => "bank_transaction",
      "data" => %{
        "transaction_id" => txn.source_id,
        "bank_account_id" => txn.bank_account_id,
        "amount" => txn.amount && Decimal.to_string(txn.amount),
        "currency" => txn.currency,
        "description" => txn.description,
        "merchant_name" => txn.merchant_name,
        "category" => txn.category,
        "transaction_type" => txn.transaction_type,
        "status" => txn.status,
        "posted_at" => format_datetime(txn.posted_at),
        "expense_account_id" => txn.expense_account_id,
        "expense_account_code" => txn.expense_account_code,
        "revenue_account_id" => txn.revenue_account_id,
        "revenue_account_code" => txn.revenue_account_code,
        "transfer_account_id" => txn.transfer_account_id,
        "transfer_account_code" => txn.transfer_account_code,
        "customer_id" => txn.customer_id,
        "vendor_id" => txn.vendor_id,
        "check_number" => txn.check_number,
        "reference_number" => txn.reference_number,
        "running_balance" => txn.running_balance && Decimal.to_string(txn.running_balance),
        "excluded_reason" => txn.excluded_reason,
        "reconciled_at" => format_datetime(txn.reconciled_at),
        "created_at" => format_datetime(txn.inserted_at)
      }
    }
  end

  def match(%{invoice: invoice} = match) do
    %{
      "object" => "bank_transaction_match",
      "document_type" => "invoice",
      "document_id" => invoice.id,
      "match_key" => "invoice:#{invoice.id}",
      "confidence" => match.confidence,
      "match_reasons" => Enum.map(match.match_reasons, &to_string/1),
      "amount_difference" => decimal_to_string(match.amount_difference),
      "days_apart" => match.days_apart,
      "amount" => decimal_to_string(invoice.total_amount || invoice.balance_due),
      "date" => format_date(invoice.document_date),
      "counterparty_name" => match_customer_name(invoice),
      "counterparty_id" => invoice.customer_id
    }
  end

  def match(%{document: document} = match) do
    %{
      "object" => "bank_transaction_match",
      "document_type" => match.document_type |> to_string(),
      "document_id" => document.id,
      "match_key" => match.match_key,
      "confidence" => match.confidence,
      "match_reasons" => Enum.map(match.match_reasons, &to_string/1),
      "amount_difference" => decimal_to_string(match.amount_difference),
      "days_apart" => match.days_apart,
      "amount" => decimal_to_string(match[:payable_amount]),
      "date" => match_date(match),
      "counterparty_name" => match[:vendor_name],
      "counterparty_id" => match[:vendor_uuid]
    }
  end

  defp format_datetime(nil), do: nil
  defp format_datetime(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
  defp format_datetime(%NaiveDateTime{} = dt), do: NaiveDateTime.to_iso8601(dt)

  defp decimal_to_string(%Decimal{} = decimal), do: Decimal.to_string(decimal)
  defp decimal_to_string(nil), do: nil
  defp decimal_to_string(value), do: to_string(value)

  defp match_customer_name(%{customer: %{name: name}}), do: name
  defp match_customer_name(_invoice), do: nil

  defp format_date(%Date{} = date), do: Date.to_iso8601(date)
  defp format_date(_date), do: nil

  defp match_date(%{payable_date: %Date{} = date}), do: Date.to_iso8601(date)
  defp match_date(_match), do: nil
end
