# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Matching.RuleMatcher do
  @moduledoc """
  Matches bank transactions against configured rules.

  Rules are evaluated in priority order (highest first). The first matching
  rule wins and its categorization is applied to the transaction.

  ## Supported Rule Types

  - `merchant`: Matches by merchant name and/or description patterns (case-insensitive contains)
  - `transfer`: Future - detect inter-account transfers
  - `payment`: Future - detect credit card payments

  ## Usage

      RuleMatcher.find_matching_rule(transaction, tenant)
      RuleMatcher.apply_rule(transaction, rule, tenant)
  """

  alias Backfill.Domains.Banking
  alias Backfill.Matching.QontoCategory
  alias Backfill.Resources.Finance.{BankTransaction, BankTransactionRule}

  require Ash.Query
  require Logger

  import Backfill.MapUtils, only: [maybe_put: 3]

  @doc """
  Finds the first matching rule for a bank transaction.

  Returns `{:ok, rule}` if a match is found, `{:ok, nil}` if no match.
  """
  def find_matching_rule(%BankTransaction{} = txn, tenant) do
    # Get enabled rules for this account (or global rules)
    case Banking.list_bank_transaction_rules_for_account(txn.bank_account_id,
           tenant: tenant.id
         ) do
      {:ok, rules} ->
        matching_rule = Enum.find(rules, &matches?(&1, txn))
        {:ok, matching_rule}

      {:error, reason} ->
        Logger.error("Failed to load rules for matching: #{inspect(reason)}")
        {:ok, nil}
    end
  end

  @doc """
  Evaluates and applies the first matching rule without posting the transaction.

  Already-categorized transactions are returned unchanged so imports and replay
  jobs never overwrite a user's account selection. An account only deduced from the Qonto
  category gives way to a rule.
  """
  def evaluate_transaction(%BankTransaction{} = txn, tenant) do
    if categorized?(txn) and not QontoCategory.deduced?(txn) do
      {:ok, :already_categorized, txn}
    else
      txn
      |> find_matching_rule(tenant)
      |> apply_evaluation(txn, tenant)
    end
  end

  defp apply_evaluation({:ok, nil}, txn, tenant) do
    with false <- QontoCategory.deduced?(txn),
         %{} = account <- QontoCategory.account(txn, tenant.id),
         {:ok, updated} <- apply_category(txn, account, tenant) do
      {:ok, :category, updated}
    else
      {:error, reason} -> {:error, reason}
      _nothing_to_deduce -> {:ok, :no_match, txn}
    end
  end

  defp apply_evaluation({:ok, rule}, txn, tenant) do
    Logger.debug("Applying matching rule to transaction",
      rule_name: rule.name,
      transaction_id: txn.id
    )

    case apply_rule(txn, rule, tenant) do
      {:ok, updated_txn} -> {:ok, {:matched, rule}, updated_txn}
      {:error, reason} -> {:error, reason}
    end
  end

  defp apply_category(txn, account, tenant) do
    metadata =
      Map.put(txn.metadata || %{}, "matched_category", %{
        "name" => txn.category,
        "account_id" => account.id
      })

    Banking.categorize_bank_transaction(
      txn,
      %{
        expense_account_id: account.id,
        expense_account_code: account.code,
        metadata: metadata
      },
      tenant: tenant.id,
      authorize?: false
    )
  end

  @doc """
  Applies a rule's categorization to a transaction.

  Returns `{:ok, updated_transaction}` or `{:error, reason}`.
  """
  def apply_rule(%BankTransaction{} = txn, %BankTransactionRule{} = rule, tenant) do
    # Build params from rule - include both account_id and account_code
    # The ID provides FK integrity, the code is for display/audit
    params =
      txn
      |> without_deduced_account()
      |> maybe_put(:transaction_type, rule.transaction_type)
      |> maybe_put(:expense_account_id, rule.expense_account_id)
      |> maybe_put(:expense_account_code, rule.expense_account_code)
      |> maybe_put(:revenue_account_id, rule.revenue_account_id)
      |> maybe_put(:revenue_account_code, rule.revenue_account_code)
      |> maybe_put(:transfer_account_id, rule.transfer_account_id)
      |> maybe_put(:transfer_account_code, rule.transfer_account_code)
      |> maybe_put(:category, rule.category)

    if Enum.all?(params, fn {_key, value} -> is_nil(value) end) do
      # Rule has no actions to apply
      {:ok, txn}
    else
      # Merge rule match metadata into params for a single atomic update
      existing_metadata = Map.delete(txn.metadata || %{}, "matched_category")

      rule_meta = %{
        "rule_id" => to_string(rule.id),
        "rule_name" => rule.name,
        "matched_at" => DateTime.utc_now() |> DateTime.to_iso8601()
      }

      updated_metadata = Map.put(existing_metadata, "matched_rule", rule_meta)
      params = Map.put(params, :metadata, updated_metadata)

      case Banking.categorize_bank_transaction(txn, params, tenant: tenant.id, authorize?: false) do
        {:ok, updated} ->
          # Record the match for analytics
          Banking.record_bank_transaction_rule_match(rule, tenant: tenant.id)
          {:ok, updated}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  @doc """
  Creates a rule from a categorized transaction.

  Used by "Save as rule" functionality in the UI.
  """
  def create_rule_from_transaction(%BankTransaction{} = txn, name, tenant, opts \\ []) do
    priority = Keyword.get(opts, :priority, 0)
    bank_account_id = Keyword.get(opts, :bank_account_id)
    actor = Keyword.get(opts, :actor)

    description_pattern = normalize_pattern(txn.description)

    # Descriptions retain the bank-provided detail needed to distinguish purchases
    # from the same merchant. Only fall back to merchant matching when no description
    # is available.
    merchant_pattern =
      if description_pattern do
        nil
      else
        normalize_pattern(txn.merchant_name)
      end

    cond do
      is_nil(description_pattern) and is_nil(merchant_pattern) ->
        {:error, :no_match_pattern}

      rule_exists?(name, tenant) ->
        {:error, :rule_exists}

      true ->
        params = %{
          tenant_id: tenant.id,
          name: name,
          rule_type: "merchant",
          priority: priority,
          enabled: true,
          merchant_pattern: merchant_pattern,
          description_pattern: description_pattern,
          bank_account_id: bank_account_id,
          transaction_type: txn.transaction_type,
          expense_account_id: txn.expense_account_id,
          expense_account_code: txn.expense_account_code,
          revenue_account_id: txn.revenue_account_id,
          revenue_account_code: txn.revenue_account_code,
          transfer_account_id: txn.transfer_account_id,
          transfer_account_code: txn.transfer_account_code,
          category: txn.category
        }

        create_opts =
          case actor do
            nil -> [tenant: tenant.id]
            actor -> [tenant: tenant.id, actor: actor]
          end

        Banking.create_bank_transaction_rule(params, create_opts)
    end
  end

  defp without_deduced_account(txn) do
    if QontoCategory.deduced?(txn),
      do: %{expense_account_id: nil, expense_account_code: nil},
      else: %{}
  end

  # Check if a rule matches a transaction
  defp matches?(%BankTransactionRule{rule_type: "merchant"} = rule, txn) do
    matches_merchant?(rule, txn) and
      matches_description?(rule, txn) and
      matches_amount?(rule, txn) and
      matches_bank_account?(rule, txn) and
      matches_direction?(rule, txn)
  end

  defp matches?(%BankTransactionRule{rule_type: _other}, _txn) do
    # Future rule types (transfer, payment) not yet implemented
    false
  end

  defp rule_exists?(name, tenant) do
    BankTransactionRule
    |> Ash.Query.filter(name == ^name)
    |> Ash.read_one(tenant: tenant.id, authorize?: false)
    |> case do
      {:ok, nil} -> false
      {:ok, _rule} -> true
      {:error, _reason} -> false
    end
  end

  defp matches_merchant?(%{merchant_pattern: nil}, _txn), do: true
  defp matches_merchant?(%{merchant_pattern: ""}, _txn), do: true

  defp matches_merchant?(%{merchant_pattern: pattern}, txn) do
    # Qonto's cleaned name can drop what the bank label, shown on screen, still says.
    pattern_lower = String.downcase(pattern)

    Enum.any?([txn.merchant_name, txn.description], fn name ->
      String.contains?(String.downcase(name || ""), pattern_lower)
    end)
  end

  defp matches_description?(%{description_pattern: nil}, _txn), do: true
  defp matches_description?(%{description_pattern: ""}, _txn), do: true

  defp matches_description?(%{description_pattern: pattern}, txn) do
    description = txn.description || ""
    pattern_lower = String.downcase(pattern)
    description_lower = String.downcase(description)
    String.contains?(description_lower, pattern_lower)
  end

  defp matches_amount?(rule, txn) do
    amount = txn.amount && Decimal.abs(txn.amount)

    min_ok =
      case rule.min_amount do
        nil -> true
        min -> amount && Decimal.compare(amount, min) != :lt
      end

    max_ok =
      case rule.max_amount do
        nil -> true
        max -> amount && Decimal.compare(amount, max) != :gt
      end

    min_ok and max_ok
  end

  # A rule sets the transaction type: it must never turn money coming in into an
  # expense, nor money going out into a deposit. Amounts are signed as on a bank
  # statement (positive = money in).
  @outflow_types ~w(expense bank_fee transfer_out credit_card_charge)
  @inflow_types ~w(deposit refund transfer_in credit_card_credit)

  defp matches_direction?(%{transaction_type: type}, %{amount: %Decimal{} = amount}) do
    cond do
      type in @outflow_types -> Decimal.negative?(amount)
      type in @inflow_types -> not Decimal.negative?(amount)
      true -> true
    end
  end

  defp matches_direction?(_rule, _txn), do: true

  defp matches_bank_account?(%{bank_account_id: nil}, _txn), do: true

  defp matches_bank_account?(%{bank_account_id: account_id}, txn) do
    txn.bank_account_id == account_id
  end

  defp categorized?(txn) do
    not is_nil(txn.expense_account_id) or
      not is_nil(txn.revenue_account_id) or
      not is_nil(txn.transfer_account_id) or
      matched_vendor_bill?(txn)
  end

  defp matched_vendor_bill?(%{transaction_type: "bill_payment", metadata: metadata})
       when is_map(metadata) do
    is_binary(metadata["matched_vendor_bill_id"]) and metadata["matched_vendor_bill_id"] != ""
  end

  defp matched_vendor_bill?(_txn), do: false

  defp normalize_pattern(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      pattern -> pattern
    end
  end

  defp normalize_pattern(_value), do: nil
end
