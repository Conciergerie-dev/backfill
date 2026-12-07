# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillMercury.Normalization do
  @moduledoc false

  alias Backfill.Connectors.{Error, Item}
  alias BackfillMercury.CreditAccounts

  def normalize(
        %{"mercury_record_type" => "credit_account", "record" => account},
        _settings,
        context
      ) do
    with {:ok, balance} <- decimal_amount(account["currentBalance"] || 0),
         {:ok, available} <- decimal_amount(account["availableBalance"] || 0) do
      {:ok,
       [
         %Item{
           document_type: "bank_account",
           source_id: account["id"],
           payload: %{
             "institution_name" => "Mercury",
             "name" => account_name(account),
             "account_type" => "credit_card",
             "currency" => currency(account),
             "current_balance" => balance,
             "available_balance" => available,
             "balance_as_of" => context["balance_as_of"],
             "status" => if(account["status"] == "active", do: "active", else: "inactive"),
             "metadata" => %{
               "mercury" => %{
                 "accountId" => account["id"],
                 "accountType" => "credit",
                 "status" => account["status"],
                 "createdAt" => account["createdAt"]
               }
             }
           }
         }
       ]}
    end
  end

  def normalize(
        %{"mercury_record_type" => "transaction", "record" => transaction},
        _settings,
        context
      ) do
    account_id = CreditAccounts.resolve(transaction, context["aliases"], context["selected_ids"])

    card_id =
      first_present([
        get_in(transaction, ["details", "creditCardInfo", "id"]),
        transaction["cardId"]
      ])

    selected_cards = context["card_ids"]

    cond do
      transaction["status"] in ~w(cancelled failed blocked) ->
        skip(transaction, "mercury_status_#{transaction["status"]}")

      is_nil(first_present([transaction["postedAt"], transaction["createdAt"]])) ->
        skip(transaction, "missing_posted_or_created_date")

      selected_cards != [] and card_id not in [nil | selected_cards] ->
        skip(transaction, "unselected_mercury_card")

      is_nil(account_id) ->
        reason =
          if CreditAccounts.credit_transaction?(transaction),
            do: "missing_backfill_credit_account",
            else: "not_mercury_credit_transaction"

        skip(transaction, reason)

      true ->
        transaction_item(transaction, account_id)
    end
  end

  def normalize(_record, _settings, _context),
    do: {:error, %Error{kind: :invalid_payload, message: "Unknown Mercury record type."}}

  def account_name(account),
    do:
      first_present([
        account["nickname"],
        account["name"],
        "Mercury IO #{String.slice(account["id"], 0, 8)}"
      ])

  defp transaction_item(transaction, account_id) do
    with {:ok, amount} <- decimal_amount(transaction["amount"]) do
      {:ok,
       [
         %Item{
           document_type: "bank_transaction",
           source_id: transaction["id"],
           references: %{"bank_account_id" => {"bank_account", account_id}},
           payload: %{
             "amount" => amount,
             "currency" => currency(transaction),
             "posted_at" => first_present([transaction["postedAt"], transaction["createdAt"]]),
             "authorized_at" => transaction["createdAt"],
             "description" =>
               ~w(bankDescription counterpartyName counterpartyNickname externalMemo note kind id)
               |> Enum.map(&transaction[&1])
               |> first_present(),
             "raw_description" =>
               first_present([
                 transaction["bankDescription"],
                 transaction["externalMemo"],
                 transaction["note"]
               ]),
             "merchant_name" =>
               first_present([
                 transaction["counterpartyName"],
                 transaction["counterpartyNickname"],
                 get_in(transaction, ["merchant", "id"])
               ]),
             "merchant_category_code" => get_in(transaction, ["merchant", "categoryCode"]),
             "category" =>
               first_present([
                 get_in(transaction, ["categoryData", "name"]),
                 transaction["mercuryCategory"],
                 get_in(transaction, ["merchant", "category"])
               ]),
             "transaction_type" => transaction_type(transaction["kind"], amount),
             "check_number" => transaction["checkNumber"],
             "reference_number" =>
               first_present([transaction["trackingNumber"], transaction["requestId"]]),
             "metadata" => %{"mercury" => transaction_metadata(transaction, account_id)}
           }
         }
       ]}
    end
  end

  defp transaction_metadata(transaction, account_id) do
    %{
      "transactionId" => transaction["id"],
      "accountId" => transaction["accountId"],
      "creditAccountId" => account_id,
      "kind" => transaction["kind"],
      "status" => transaction["status"],
      "dashboardLink" => transaction["dashboardLink"],
      "creditAccountPeriodId" => transaction["creditAccountPeriodId"],
      "cardId" => get_in(transaction, ["details", "creditCardInfo", "id"]),
      "cardPaymentMethod" => get_in(transaction, ["details", "creditCardInfo", "paymentMethod"]),
      "mercuryCategory" => transaction["mercuryCategory"],
      "categoryId" => get_in(transaction, ["categoryData", "id"]),
      "categoryName" => get_in(transaction, ["categoryData", "name"]),
      "compliantWithReceiptPolicy" => transaction["compliantWithReceiptPolicy"],
      "hasGeneratedReceipt" => transaction["hasGeneratedReceipt"],
      "attachmentCount" => length(List.wrap(transaction["attachments"])),
      "relatedTransactionIds" =>
        transaction
        |> Map.get("relatedTransactions", [])
        |> List.wrap()
        |> Enum.flat_map(fn
          %{"id" => id} when is_binary(id) -> [id]
          _record -> []
        end),
      "glAllocations" => transaction["glAllocations"] || [],
      "currencyExchangeInfo" => transaction["currencyExchangeInfo"]
    }
  end

  defp transaction_type("creditCardTransaction", _amount), do: "credit_card_charge"
  defp transaction_type("creditCardCredit", _amount), do: "credit_card_credit"

  defp transaction_type(kind, _amount)
       when kind in ~w(cardInternationalTransactionFee wireFee personalBankingSubscriptionFee billingEngineSubscriptionFee),
       do: "bank_fee"

  defp transaction_type(kind, _amount)
       when kind in ~w(cardInternationalTransactionFeeRebate cardInternationalTransactionFeeReversal cardInternationalTransactionFeeRebateReversal),
       do: "credit_card_credit"

  defp transaction_type(_kind, amount),
    do: if(Decimal.positive?(Decimal.new(amount)), do: "credit_card_payment", else: "expense")

  defp currency(record) do
    [
      record["currency"],
      record["currencyCode"],
      record["accountCurrency"],
      get_in(record, ["currencyExchangeInfo", "toCurrency"]),
      get_in(record, ["currencyExchangeInfo", "currency"]),
      "USD"
    ]
    |> first_present()
    |> String.upcase()
  end

  defp first_present(values), do: Enum.find(values, &(&1 not in [nil, false, ""]))

  defp skip(transaction, reason),
    do: {:skip, reason, %{"sourceId" => transaction["id"], "documentType" => "bank_transaction"}}

  defp decimal_amount(value) when is_integer(value), do: {:ok, Integer.to_string(value) <> ".00"}

  defp decimal_amount(value) when is_binary(value) and byte_size(value) <= 100 do
    case Decimal.parse(value) do
      {%Decimal{coef: coefficient, exp: exponent} = decimal, ""}
      when is_integer(coefficient) and exponent in -100..100 ->
        amount = Decimal.to_string(decimal, :normal)

        amount =
          case String.split(amount, ".") do
            [whole] -> whole <> ".00"
            [whole, fractional] -> whole <> "." <> String.pad_trailing(fractional, 2, "0")
          end

        {:ok, amount}

      _invalid ->
        invalid_amount()
    end
  end

  defp decimal_amount(_value), do: invalid_amount()

  defp invalid_amount,
    do:
      {:error,
       %Error{kind: :invalid_payload, message: "Mercury returned an invalid exact amount."}}
end
