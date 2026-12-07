# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

# credo:disable-for-this-file Credo.Check.Refactor.Nesting

defmodule Backfill.Matching.TransferDetector do
  @moduledoc """
  Suggests possible internal transfers between bank accounts.

  A transfer is identified when:
  1. Two transactions have matching absolute amounts
  2. They have opposite signs (one positive, one negative)
  3. They occur within a configurable date window (default: 3 days)
  4. They are on different bank accounts

  Amount, date, account, and text similarity are display-only heuristics. They
  never establish mutation causation, and this module cannot create a pair or
  update either transaction without separately persisted exact pair authority.

  ## Usage

      TransferDetector.detect_transfers(bank_account, tenant)
      TransferDetector.find_transfer_match(transaction, tenant)
  """

  alias Backfill.Resources.Finance.BankTransaction

  require Ash.Query

  @default_date_window_days 3

  @doc """
  Finds a potential transfer match for a transaction.

  Returns `{:ok, matching_transaction}` if found, `{:ok, nil}` if no match.
  """
  def find_transfer_match(%BankTransaction{} = txn, tenant, opts \\ []) do
    date_window = Keyword.get(opts, :date_window_days, @default_date_window_days)

    # Only look for matches if this looks like a transfer
    if transfer_candidate?(txn) do
      find_matching_transaction(txn, tenant, date_window)
    else
      {:ok, nil}
    end
  end

  @doc """
  Rejects heuristic mutation. Pairing requires a separately persisted exact authority.
  """
  def link_transfer_pair(%BankTransaction{}, %BankTransaction{}, _tenant),
    do: {:error, :persisted_transfer_pair_authority_required}

  @doc """
  Scans for unlinked transfers in a bank account.

  Returns list of potential transfer pairs found.
  """
  def detect_transfers(bank_account_id, tenant, opts \\ []) do
    date_window = Keyword.get(opts, :date_window_days, @default_date_window_days)
    auto_link = Keyword.get(opts, :auto_link, false)

    # Get unlinked transfer candidates from this account
    case get_transfer_candidates(bank_account_id, tenant) do
      {:ok, candidates} ->
        pairs =
          candidates
          |> Enum.map(fn txn ->
            case find_matching_transaction(txn, tenant, date_window) do
              {:ok, nil} -> nil
              {:ok, match} -> {txn, match}
            end
          end)
          |> Enum.reject(&is_nil/1)
          |> Enum.uniq_by(fn {t1, t2} ->
            # Dedupe pairs (A,B) and (B,A)
            Enum.sort([t1.id, t2.id])
          end)

        if auto_link,
          do: {:error, :persisted_transfer_pair_authority_required},
          else: {:ok, pairs}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Check if transaction looks like a transfer candidate
  defp transfer_candidate?(txn) do
    # Must not already be linked
    # Must not be excluded
    # Must have a transfer-like type or description
    is_nil(txn.transfer_pair_id) and
      txn.status != "excluded" and
      (txn.transaction_type in ["transfer_in", "transfer_out"] or
         transfer_description?(txn.description) or
         transfer_description?(txn.merchant_name))
  end

  defp transfer_description?(nil), do: false

  defp transfer_description?(text) do
    lower = String.downcase(text)

    String.contains?(lower, ["transfer", "xfer", "ach", "wire"]) or
      String.contains?(lower, ["from checking", "to checking", "from savings", "to savings"])
  end

  defp find_matching_transaction(txn, tenant, date_window_days) do
    # Calculate date range
    txn_date = DateTime.to_date(txn.posted_at)
    start_date = Date.add(txn_date, -date_window_days)
    end_date = Date.add(txn_date, date_window_days)

    {:ok, start_dt} = DateTime.new(start_date, ~T[00:00:00], "Etc/UTC")
    {:ok, end_dt} = DateTime.new(end_date, ~T[23:59:59], "Etc/UTC")

    # Look for matching amount with opposite sign on different account
    target_amount = Decimal.negate(txn.amount)

    query =
      BankTransaction
      |> Ash.Query.filter(
        tenant_id == ^txn.tenant_id and
          bank_account_id != ^txn.bank_account_id and
          amount == ^target_amount and
          posted_at >= ^start_dt and
          posted_at <= ^end_dt and
          is_nil(transfer_pair_id) and
          status != "excluded"
      )
      |> Ash.Query.limit(1)

    case Ash.read(query, tenant: tenant.id, authorize?: false) do
      {:ok, [match | _]} -> {:ok, match}
      {:ok, []} -> {:ok, nil}
      {:error, reason} -> {:error, reason}
    end
  end

  defp get_transfer_candidates(bank_account_id, tenant) do
    query =
      BankTransaction
      |> Ash.Query.filter(
        bank_account_id == ^bank_account_id and
          is_nil(transfer_pair_id) and
          status != "excluded" and
          (transaction_type in ["transfer_in", "transfer_out"] or
             contains(description, "transfer") or
             contains(description, "xfer"))
      )

    Ash.read(query, tenant: tenant.id, authorize?: false)
  end
end
