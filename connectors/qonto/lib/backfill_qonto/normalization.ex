# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillQonto.Normalization do
  @moduledoc false

  alias Backfill.Connectors.{Error, Item}

  def normalize(
        %{"qonto_record_type" => "account", "record" => %{"currency" => "EUR"} = account},
        _settings,
        context
      ) do
    with {:ok, balance} <- euros(account["balance_cents"]),
         {:ok, available} <- euros(account["authorized_balance_cents"]) do
      {:ok,
       [
         %Item{
           document_type: "bank_account",
           source_id: account["id"],
           payload: %{
             "institution_name" => "Qonto",
             "name" => account_name(account),
             "mask" => mask(account["iban"]),
             "account_type" => "checking",
             "currency" => "EUR",
             "current_balance" => balance,
             "available_balance" => available,
             "balance_as_of" => context["balance_as_of"],
             "status" => if(account["status"] == "closed", do: "closed", else: "active"),
             "metadata" => %{
               "qonto" => %{"accountId" => account["id"], "main" => account["main"] == true}
             }
           }
         }
       ]}
    end
  end

  def normalize(%{"qonto_record_type" => "account", "record" => account}, _settings, _context),
    do: skip(account, "bank_account", "qonto_unsupported_currency")

  def normalize(
        %{"qonto_record_type" => "transaction", "record" => transaction},
        _settings,
        context
      ) do
    cond do
      transaction["status"] != "completed" ->
        skip(transaction, "qonto_not_completed")

      blank?(transaction["settled_at"]) ->
        skip(transaction, "missing_settled_at")

      transaction["side"] not in ~w(debit credit) ->
        skip(transaction, "qonto_unknown_side")

      transaction["currency"] != "EUR" ->
        skip(transaction, "qonto_unsupported_currency")

      transaction["bank_account_id"] not in context["selected_ids"] ->
        skip(transaction, "unselected_qonto_account")

      true ->
        transaction_item(transaction)
    end
  end

  def normalize(_record, _settings, _context),
    do: {:error, %Error{kind: :invalid_payload, message: "Unknown Qonto record type."}}

  def account_name(account),
    do: first_present([account["name"], "Qonto #{String.slice(account["id"], 0, 8)}"])

  defp transaction_item(%{"amount_cents" => cents, "side" => side} = transaction)
       when is_integer(cents) and cents >= 0 do
    {:ok, amount} = euros(if side == "debit", do: -cents, else: cents)

    {:ok,
     [
       %Item{
         document_type: "bank_transaction",
         source_id: transaction["id"],
         references: %{"bank_account_id" => {"bank_account", transaction["bank_account_id"]}},
         payload: %{
           "amount" => amount,
           "currency" => "EUR",
           "posted_at" => transaction["settled_at"],
           "authorized_at" => transaction["emitted_at"],
           "description" => present(transaction, ~w(label clean_counterparty_name reference id)),
           "raw_description" => present(transaction, ~w(reference label)),
           "merchant_name" => present(transaction, ~w(clean_counterparty_name label)),
           "category" =>
             first_present([
               get_in(transaction, ["cashflow_category", "name"]),
               transaction["category"]
             ]),
           "transaction_type" => transaction_type(side, transaction["operation_type"]),
           "reference_number" => present(transaction, ~w(reference)),
           "metadata" => %{"qonto" => metadata(transaction)}
         }
       }
     ]}
  end

  defp transaction_item(_transaction), do: invalid_amount()

  defp metadata(transaction) do
    %{
      "transactionId" => transaction["transaction_id"],
      "operationType" => transaction["operation_type"],
      "vatAmountCents" => transaction["vat_amount_cents"],
      "vatRate" => transaction["vat_rate"],
      "note" => transaction["note"],
      "reference" => transaction["reference"],
      "attachmentCount" => length(List.wrap(transaction["attachment_ids"])),
      "cardLastDigits" => transaction["card_last_digits"]
    }
  end

  defp transaction_type("debit", "qonto_fee"), do: "bank_fee"
  defp transaction_type("debit", _operation), do: "expense"
  defp transaction_type("credit", operation) when operation in ~w(card qonto_fee), do: "refund"
  defp transaction_type("credit", _operation), do: "deposit"

  defp euros(cents) when is_integer(cents) do
    sign = if cents < 0, do: "-", else: ""
    units = cents |> abs() |> Integer.to_string() |> String.pad_leading(3, "0")
    {whole, fraction} = String.split_at(units, -2)
    {:ok, sign <> whole <> "." <> fraction}
  end

  defp euros(_cents), do: invalid_amount()

  defp mask(iban) when is_binary(iban) and byte_size(iban) >= 4, do: String.slice(iban, -4, 4)
  defp mask(_iban), do: nil

  defp skip(record, type \\ "bank_transaction", reason),
    do: {:skip, reason, %{"sourceId" => record["id"], "documentType" => type}}

  defp present(record, keys), do: keys |> Enum.map(&record[&1]) |> first_present()
  defp first_present(values), do: Enum.find(values, &(not blank?(&1)))
  defp blank?(value), do: value in [nil, ""]

  defp invalid_amount,
    do:
      {:error,
       %Error{kind: :invalid_payload, message: "Qonto returned an invalid amount in cents."}}
end
