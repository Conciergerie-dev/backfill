# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

# credo:disable-for-this-file Credo.Check.Refactor.Nesting

defmodule Backfill.Matching.CreditCardPaymentDetector do
  @moduledoc """
  Suggests possible credit card payments from bank accounts.

  A credit card payment is identified when:
  1. A bank account has a debit (negative amount) that looks like a CC payment
  2. A credit card account has a matching credit (positive amount from card's perspective)
  3. They occur within a configurable date window (default: 5 days for CC processing lag)

  Amount, date, account, and description similarity are display-only
  heuristics. They never establish mutation causation, and this module cannot
  create a pair or update either transaction without separately persisted exact
  pair authority.

  ## Usage

      CreditCardPaymentDetector.detect_cc_payments(bank_account, tenant)
      CreditCardPaymentDetector.find_cc_payment_match(transaction, tenant)
  """

  alias Backfill.Domains.Banking
  alias Backfill.Resources.Finance.BankAccount
  alias Backfill.Resources.Finance.BankTransaction

  require Ash.Query

  @default_date_window_days 5

  @doc """
  Finds a potential credit card payment match for a bank transaction.

  Returns `{:ok, matching_transaction}` if found, `{:ok, nil}` if no match.
  """
  def find_cc_payment_match(%BankTransaction{} = txn, tenant, opts \\ []) do
    date_window = Keyword.get(opts, :date_window_days, @default_date_window_days)

    # Only look for matches if this looks like a CC payment
    if cc_payment_candidate?(txn, tenant) do
      find_matching_cc_transaction(txn, tenant, date_window)
    else
      {:ok, nil}
    end
  end

  @doc """
  Rejects heuristic mutation. Pairing requires a separately persisted exact authority.
  """
  def link_cc_payment_pair(%BankTransaction{}, %BankTransaction{}, _tenant),
    do: {:error, :persisted_credit_card_pair_authority_required}

  @doc """
  Scans for unlinked credit card payments in a bank account.

  Returns list of potential payment pairs found.
  """
  def detect_cc_payments(bank_account_id, tenant, opts \\ []) do
    date_window = Keyword.get(opts, :date_window_days, @default_date_window_days)
    auto_link = Keyword.get(opts, :auto_link, false)

    # Get unlinked CC payment candidates from this bank account
    case get_cc_payment_candidates(bank_account_id, tenant) do
      {:ok, candidates} ->
        pairs =
          candidates
          |> Enum.map(fn txn ->
            case find_matching_cc_transaction(txn, tenant, date_window) do
              {:ok, nil} -> nil
              {:ok, match} -> {txn, match}
            end
          end)
          |> Enum.reject(&is_nil/1)
          |> Enum.uniq_by(fn {t1, t2} ->
            # Dedupe pairs
            Enum.sort([t1.id, t2.id])
          end)

        if auto_link,
          do: {:error, :persisted_credit_card_pair_authority_required},
          else: {:ok, pairs}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Check if transaction looks like a CC payment candidate
  defp cc_payment_candidate?(txn, tenant) do
    # Must not already be linked
    # Must not be excluded
    # Must be a debit (negative) on a bank account
    # Must be from a checking/savings account (not a credit card)
    # Must have CC payment indicator in description or merchant name
    is_nil(txn.transfer_pair_id) and
      txn.status != "excluded" and
      Decimal.negative?(txn.amount) and
      is_bank_account?(txn.bank_account_id, tenant) and
      (cc_payment_description?(txn.description) or cc_payment_description?(txn.merchant_name))
  end

  defp is_bank_account?(bank_account_id, tenant) do
    case Banking.get_bank_account(bank_account_id, tenant: tenant.id) do
      {:ok, account} -> account.account_type in ["checking", "savings"]
      _ -> false
    end
  end

  defp cc_payment_description?(nil), do: false

  defp cc_payment_description?(text) do
    lower = String.downcase(text)

    # Common CC payment patterns
    String.contains?(lower, ["amex", "american express"]) or
      String.contains?(lower, ["chase card", "chase credit"]) or
      String.contains?(lower, ["visa", "mastercard", "discover"]) or
      String.contains?(lower, ["credit card", "creditcard", "cc payment"]) or
      String.contains?(lower, ["card payment", "card pmt"]) or
      String.contains?(lower, ["autopay", "auto pay"])
  end

  defp find_matching_cc_transaction(txn, tenant, date_window_days) do
    # Calculate date range (CC payments may take a few days to post)
    txn_date = DateTime.to_date(txn.posted_at)
    start_date = Date.add(txn_date, -date_window_days)
    end_date = Date.add(txn_date, date_window_days)

    {:ok, start_dt} = DateTime.new(start_date, ~T[00:00:00], "Etc/UTC")
    {:ok, end_dt} = DateTime.new(end_date, ~T[23:59:59], "Etc/UTC")

    # Look for matching payment on a credit card account
    # Bank debit is negative, CC payment credit is positive
    target_amount = Decimal.negate(txn.amount)

    # First, find credit card accounts for this tenant
    case get_credit_card_account_ids(tenant) do
      {:ok, cc_account_ids} when cc_account_ids != [] ->
        query =
          BankTransaction
          |> Ash.Query.filter(
            tenant_id == ^txn.tenant_id and
              bank_account_id in ^cc_account_ids and
              amount == ^target_amount and
              posted_at >= ^start_dt and
              posted_at <= ^end_dt and
              is_nil(transfer_pair_id) and
              status != "excluded"
          )
          |> Ash.Query.filter(
            # Look for payment-related descriptions on CC side
            contains(description, "payment") or
              contains(description, "thank you") or
              contains(description, "received")
          )
          |> Ash.Query.limit(1)

        case Ash.read(query, tenant: tenant.id, authorize?: false) do
          {:ok, [match | _]} -> {:ok, match}
          {:ok, []} -> {:ok, nil}
          {:error, reason} -> {:error, reason}
        end

      {:ok, []} ->
        # No credit card accounts, no match possible
        {:ok, nil}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp get_credit_card_account_ids(tenant) do
    query =
      BankAccount
      |> Ash.Query.filter(account_type == "credit_card" and tenant_id == ^tenant.id)
      |> Ash.Query.select([:id])

    case Ash.read(query, tenant: tenant.id, authorize?: false) do
      {:ok, accounts} -> {:ok, Enum.map(accounts, & &1.id)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp get_cc_payment_candidates(bank_account_id, tenant) do
    query =
      BankTransaction
      |> Ash.Query.filter(
        bank_account_id == ^bank_account_id and
          is_nil(transfer_pair_id) and
          status != "excluded" and
          amount < 0 and
          (contains(description, "amex") or
             contains(description, "credit card") or
             contains(description, "card payment") or
             contains(description, "chase card") or
             contains(description, "visa") or
             contains(description, "mastercard"))
      )

    Ash.read(query, tenant: tenant.id, authorize?: false)
  end
end
