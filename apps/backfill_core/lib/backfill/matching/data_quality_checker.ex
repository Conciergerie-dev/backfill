# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Matching.DataQualityChecker do
  @moduledoc """
  Checks bank transactions for data quality issues.

  Detects:
  - Duplicate transactions (same amount/date/merchant)
  - Large/unusual amounts

  ## Usage

      DataQualityChecker.check_transaction(transaction, tenant)
      DataQualityChecker.check_account(bank_account_id, tenant)
  """

  alias Backfill.Resources.Finance.BankTransaction

  require Ash.Query

  @large_amount_threshold Decimal.new("10000")

  @doc """
  Checks a single transaction for data quality issues.

  Returns a list of issues found:
  [
    {:duplicate, matching_transaction_id},
    {:large_amount, amount}
  ]
  """
  def check_transaction(%BankTransaction{} = txn, tenant) do
    issues = []

    issues =
      case check_duplicate(txn, tenant) do
        {:ok, nil} -> issues
        {:ok, dup} -> [{:duplicate, dup.id} | issues]
      end

    issues =
      if large_amount?(txn) do
        [{:large_amount, Decimal.abs(txn.amount)} | issues]
      else
        issues
      end

    issues
  end

  @doc """
  Checks all transactions in a bank account for quality issues.

  Returns a map of transaction_id => [issues].
  """
  def check_account(bank_account_id, tenant, opts \\ []) do
    limit = Keyword.get(opts, :limit, 500)

    case get_transactions_for_account(bank_account_id, tenant, limit) do
      {:ok, transactions} ->
        issues_map =
          transactions
          |> Stream.map(fn txn ->
            issues = check_transaction(txn, tenant)
            {txn.id, issues}
          end)
          |> Stream.reject(fn {_id, issues} -> Enum.empty?(issues) end)
          |> Map.new()

        {:ok, issues_map}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Finds potential duplicate transactions for a given transaction.

  Duplicates are transactions with:
  - Same absolute amount
  - Same date (or within 1 day)
  - Similar description/merchant
  """
  def find_duplicates(%BankTransaction{} = txn, tenant) do
    txn_date = DateTime.to_date(txn.posted_at)
    start_date = Date.add(txn_date, -1)
    end_date = Date.add(txn_date, 1)

    {:ok, start_dt} = DateTime.new(start_date, ~T[00:00:00], "Etc/UTC")
    {:ok, end_dt} = DateTime.new(end_date, ~T[23:59:59], "Etc/UTC")

    abs_amount = Decimal.abs(txn.amount)

    query =
      BankTransaction
      |> Ash.Query.filter(
        tenant_id == ^txn.tenant_id and
          bank_account_id == ^txn.bank_account_id and
          id != ^txn.id and
          posted_at >= ^start_dt and
          posted_at <= ^end_dt
      )

    case Ash.read(query, tenant: tenant.id) do
      {:ok, candidates} ->
        duplicates =
          candidates
          |> Enum.filter(fn candidate ->
            # Same absolute amount
            # Similar description
            Decimal.equal?(Decimal.abs(candidate.amount), abs_amount) and
              similar_description?(txn, candidate)
          end)

        {:ok, duplicates}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Returns summary stats for data quality issues in an account.
  """
  def account_summary(bank_account_id, tenant) do
    case check_account(bank_account_id, tenant) do
      {:ok, issues_map} ->
        summary = %{
          total_issues: map_size(issues_map),
          duplicates: count_issue_type(issues_map, :duplicate),
          large_amounts: count_issue_type(issues_map, :large_amount),
          stale_unmatched: count_issue_type(issues_map, :stale_unmatched)
        }

        {:ok, summary}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Private functions

  defp check_duplicate(txn, tenant) do
    case find_duplicates(txn, tenant) do
      {:ok, [first | _]} -> {:ok, first}
      {:ok, []} -> {:ok, nil}
      error -> error
    end
  end

  defp large_amount?(txn) do
    Decimal.compare(Decimal.abs(txn.amount), @large_amount_threshold) != :lt
  end

  defp similar_description?(txn1, txn2) do
    # Normalize and compare descriptions
    desc1 = normalize_text(txn1.description) || normalize_text(txn1.merchant_name) || ""
    desc2 = normalize_text(txn2.description) || normalize_text(txn2.merchant_name) || ""

    # Exact match or significant overlap
    desc1 == desc2 or
      (String.length(desc1) > 5 and String.contains?(desc2, desc1)) or
      (String.length(desc2) > 5 and String.contains?(desc1, desc2))
  end

  defp normalize_text(nil), do: nil

  defp normalize_text(text) do
    text
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]/, "")
  end

  defp get_transactions_for_account(bank_account_id, tenant, limit) do
    BankTransaction
    |> Ash.Query.filter(bank_account_id == ^bank_account_id)
    |> Ash.Query.sort(posted_at: :desc)
    |> Ash.Query.limit(limit)
    |> Ash.read(tenant: tenant.id)
  end

  defp count_issue_type(issues_map, type) do
    issues_map
    |> Enum.count(fn {_id, issues} ->
      Enum.any?(issues, fn
        {^type, _} -> true
        _ -> false
      end)
    end)
  end
end
