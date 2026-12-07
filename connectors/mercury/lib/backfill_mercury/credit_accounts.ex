# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillMercury.CreditAccounts do
  @moduledoc false

  @period_fields ~w(currentPeriod period periods creditAccountPeriods statementPeriods)
  @card_fields ~w(cards physicalCards virtualCards)

  def aliases(accounts) do
    accounts
    |> Enum.flat_map(fn account ->
      account |> account_aliases() |> Enum.map(&{&1, account["id"]})
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {identifier, account_ids} ->
      case Enum.uniq(account_ids) do
        [account_id] -> {identifier, account_id}
        _ambiguous -> {identifier, nil}
      end
    end)
  end

  defp account_aliases(account) do
    periods = nested_records(account, @period_fields)
    cards = nested_records(account, @card_fields)

    ([account["id"], account["accountId"], account["creditAccountId"]] ++
       Enum.flat_map(
         periods,
         &(Map.take(&1, ~w(id periodId creditAccountPeriodId)) |> Map.values())
       ) ++
       Enum.flat_map(cards, &(Map.take(&1, ~w(id cardId)) |> Map.values())) ++
       string_list(account["cardIds"]))
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
  end

  def resolve(transaction, aliases, selected_ids) do
    candidates = candidates(transaction)

    matches =
      candidates
      |> Enum.map(&Map.get(aliases, &1))
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    case matches do
      [account_id] ->
        if account_id in selected_ids, do: account_id

      [] ->
        known_alias? = Enum.any?(candidates, &Map.has_key?(aliases, &1))

        if not known_alias? and credit_transaction?(transaction) and length(selected_ids) == 1,
          do: hd(selected_ids)

      _conflicting_accounts ->
        nil
    end
  end

  def credit_transaction?(transaction) do
    kind = transaction["kind"] || ""

    (is_binary(kind) and
       (String.starts_with?(kind, "creditCard") or
          String.starts_with?(kind, "cardInternationalTransactionFee"))) or
      kind == "creditAccountPayment" or is_binary(transaction["creditAccountId"]) or
      is_binary(transaction["creditAccountPeriodId"]) or
      is_binary(get_in(transaction, ["details", "creditCardInfo", "id"]))
  end

  def string_list(value) when is_binary(value), do: String.split(value, ~r/[,\s]+/, trim: true)
  def string_list(value) when is_list(value), do: Enum.flat_map(value, &string_list/1)
  def string_list(_value), do: []

  defp candidates(transaction) do
    card = get_in(transaction, ["details", "creditCardInfo"]) || %{}

    [
      transaction["accountId"],
      transaction["creditAccountId"],
      transaction["credit_account_id"],
      transaction["creditAccount"],
      transaction["creditAccountPeriodId"],
      transaction["credit_account_period_id"],
      transaction["creditAccountPeriod"],
      card["id"],
      card["cardId"],
      card["creditAccountPeriodId"],
      card["credit_account_period_id"],
      card["creditAccountId"],
      card["credit_account_id"],
      card["accountId"],
      card["creditAccount"],
      transaction["cardId"],
      transaction["card"]
    ]
    |> Enum.map(fn
      %{"id" => id} -> id
      value -> value
    end)
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
  end

  defp nested_records(account, keys) do
    keys
    |> Enum.flat_map(fn key -> List.wrap(account[key]) end)
    |> Enum.filter(&is_map/1)
  end
end
