# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.PayoutPack do
  @moduledoc """
  Policy Pack to transform Stripe payout documents into journal entries.

  Creates balanced journal entries for payouts from Stripe to bank:
  - Bank Account debit for net payout amount
  - Stripe Clearing credit for net payout amount

  Payouts represent the transfer of funds from the Stripe clearing account
  (where payments accumulate) to the merchant's bank account.

  ## Account Flow

      Stripe Clearing (liability) → Bank Account (asset)

  The Stripe clearing account is credited (reduced) as funds leave Stripe,
  and the bank account is debited (increased) as funds arrive.
  """

  @behaviour Backfill.Policies.Registry

  alias Backfill.Policies.DimensionExtractor
  import Backfill.Policies.PackHelpers

  @impl true
  def execute(canonical_version, config) do
    with :ok <- validate_canonical(canonical_version),
         {:ok, account_map} <- resolve_account_codes(config),
         {:ok, entry_attrs} <- build_journal_entry(canonical_version, account_map),
         {:ok, lines} <- build_journal_lines(canonical_version, account_map),
         :ok <- validate_balance(lines) do
      {:ok, %{entry: entry_attrs, lines: declare_valuation_basis(lines)}}
    end
  end

  defp resolve_account_codes(config) do
    map = validate_account_map(config)
    validate_required_slots(map, ["bank", "stripe_clearing"])
  end

  defp build_journal_entry(canonical_version, _account_map) do
    payout_id = get_in(canonical_version.payload, ["payout_id"]) || "Unknown"

    {:ok,
     %{
       entry_date: entry_date(canonical_version),
       memo: "Stripe Payout #{payout_id}",
       status: :draft
     }}
  end

  defp build_journal_lines(canonical_version, account_map) do
    total = get_total_amount_with_fallback(canonical_version)

    # Bank Account debit line (increase asset)
    bank_line = %{
      account_id: get_in(account_map, ["bank", :id]),
      debit_amount: total,
      credit_amount: nil,
      source_version_id: canonical_version.id,
      source_line_id: nil,
      dimensions: build_dimensions(canonical_version),
      memo: "Bank Deposit from Stripe",
      line_number: 1
    }

    # Stripe Clearing credit line (reduce liability/clearing)
    clearing_line = %{
      account_id: get_in(account_map, ["stripe_clearing", :id]),
      debit_amount: nil,
      credit_amount: total,
      source_version_id: canonical_version.id,
      source_line_id: nil,
      dimensions: build_dimensions(canonical_version),
      memo: "Stripe Clearing",
      line_number: 2
    }

    {:ok, [bank_line, clearing_line]}
  end

  defp build_dimensions(canonical_version) do
    payout_id = get_in(canonical_version.payload, ["payout_id"])
    context = if payout_id, do: %{"payout_id" => payout_id}, else: %{}

    DimensionExtractor.build_header_line_dimensions(canonical_version, context)
  end
end
