# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.BankTransactionPostingService do
  @moduledoc """
  Shared categorize-and-post pipeline for standard bank transactions.

  Used by the banking review screen and the dashboard "To approve" queue so
  both flows take the same path through the authenticated bank mutation service.
  Categorization, the registered target workflow, bank state, and linkage are
  committed together; stale posted-version links are never cleared as a repair
  side effect.

  Invoice payments and unmatched bill payments are intentionally not handled
  here — they require match selection and flow through `InvoiceMatcher` /
  `BillMatcher` in the banking UI. Pre-matched `bill_payment` transactions
  carrying a `matched_vendor_bill_id` delegate to
  `BankTransactionMutationService.post/3` (auto-posting the draft bill when
  needed).
  """

  alias Backfill.Finance.BankTransactionMutationService
  alias Backfill.Inbox.DocumentApproval.QontoMatch

  @expense_types ["expense", "bank_fee", "credit_card_charge", "credit_card_credit", "refund"]
  @revenue_types ["deposit"]
  @transfer_types ["transfer_in", "transfer_out", "credit_card_payment"]

  @doc """
  Validates that categorization params carry the account required by the
  transaction type. Accepts atom- or string-keyed params (LiveView forms use
  string keys). Types that post through matching flows (invoice/bill payment)
  and unknown types return `:ok` — they are validated elsewhere.
  """
  def validate_required_account(params) do
    type = fetch(params, :transaction_type)

    cond do
      type in @expense_types and is_nil(fetch(params, :expense_account_id)) ->
        {:error, "Expense account is required for #{type_label(type)} transactions"}

      type in @revenue_types and is_nil(fetch(params, :revenue_account_id)) ->
        {:error, "Income account is required for deposit transactions"}

      type in @transfer_types and is_nil(fetch(params, :transfer_account_id)) ->
        {:error, "Transfer account is required for #{type_label(type)} transactions"}

      true ->
        :ok
    end
  end

  @doc """
  Builds categorize params from a transaction's own suggested fields when
  they are complete enough for one-click posting.

  Accepts a `BankTransaction` or any map with the same categorization keys
  (`:transaction_type`, the three account ids, `:category`, `:vendor_id`,
  `:customer_id`). Returns `{:ok, params}` or `:incomplete`.
  """
  def suggested_categorize_params(txn) do
    case {Map.get(txn, :transaction_type), QontoMatch.matched_vendor_bill_id(txn)} do
      {"bill_payment", bill_id} when is_binary(bill_id) ->
        {:ok,
         %{transaction_type: "bill_payment", matched_vendor_bill_id: bill_id}
         |> maybe_put(:category, Map.get(txn, :category))
         |> maybe_put(:vendor_id, Map.get(txn, :vendor_id))}

      {type, _bill_id} ->
        suggested_account_params(txn, type)
    end
  end

  defp suggested_account_params(txn, type) do
    cond do
      type in @expense_types and Map.get(txn, :expense_account_id) ->
        {:ok, suggestion(txn, type, :expense_account_id)}

      type in @revenue_types and Map.get(txn, :revenue_account_id) ->
        {:ok, suggestion(txn, type, :revenue_account_id)}

      type in @transfer_types and Map.get(txn, :transfer_account_id) ->
        {:ok, suggestion(txn, type, :transfer_account_id)}

      true ->
        :incomplete
    end
  end

  @doc """
  Whether the transaction carries a complete categorization suggestion and
  can be posted without further input.
  """
  def suggestion_complete?(txn), do: match?({:ok, _}, suggested_categorize_params(txn))

  @doc """
  Returns the account id a transaction's suggestion points at, or `nil`.
  """
  def suggested_account_id(txn) do
    type = Map.get(txn, :transaction_type)

    cond do
      type in @expense_types -> Map.get(txn, :expense_account_id)
      type in @revenue_types -> Map.get(txn, :revenue_account_id)
      type in @transfer_types -> Map.get(txn, :transfer_account_id)
      true -> nil
    end
  end

  @doc """
  Applies categorization and posts through one registered resource mutation.

  Pass `actor:` in `opts` — categorization is the user-initiated step, and the
  audit trail attributes the approval to it.

  Categorization, target mutation, journal enqueue, edge, and bank status are
  one transaction. A failure therefore never leaves a "categorized but posting
  failed" partial state.
  """
  def categorize_and_post(transaction, categorize_params, tenant, opts \\ []) do
    command_opts =
      opts
      |> Keyword.put_new(:surface, :ui)
      |> Keyword.put_new(
        :executor_id,
        "Backfill.Finance.BankTransactionPostingService/categorize_and_post"
      )

    result =
      if transaction.transaction_type == "bill_payment" and
           fetch(categorize_params, :transaction_type) == "bill_payment" and
           is_binary(QontoMatch.matched_vendor_bill_id(transaction)) do
        BankTransactionMutationService.post(
          transaction,
          tenant,
          Keyword.put_new(command_opts, :categorization, categorize_params)
        )
      else
        BankTransactionMutationService.categorize_and_post(
          transaction,
          categorize_params,
          tenant,
          command_opts
        )
      end

    case result do
      {:ok, result} -> {:ok, result.bank_transaction}
      {:error, reason} -> {:error, {:post, transaction, reason}}
    end
  end

  defp suggestion(txn, type, account_field) do
    %{
      :transaction_type => type,
      account_field => Map.get(txn, account_field)
    }
    |> maybe_put(:category, Map.get(txn, :category))
    |> maybe_put(:vendor_id, Map.get(txn, :vendor_id))
    |> maybe_put(:customer_id, Map.get(txn, :customer_id))
  end

  defp maybe_put(params, _key, nil), do: params
  defp maybe_put(params, key, value), do: Map.put(params, key, value)

  defp fetch(params, key) when is_atom(key) do
    case Map.get(params, key, Map.get(params, Atom.to_string(key))) do
      "" -> nil
      value -> value
    end
  end

  defp type_label("bank_fee"), do: "bank fee"
  defp type_label("credit_card_charge"), do: "credit card charge"
  defp type_label("transfer_in"), do: "transfer in"
  defp type_label("transfer_out"), do: "transfer out"
  defp type_label("credit_card_payment"), do: "credit card payment"
  defp type_label(other), do: other
end
