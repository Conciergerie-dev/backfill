# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.PayoutReversalPack do
  @moduledoc """
  Policy Pack to transform Stripe payout reversal documents into journal entries.

  Creates balanced journal entries that reverse a previous payout:
  - Stripe Clearing debit (funds returned to Stripe)
  - Bank Account credit (funds debited from bank)

  ## Account Flow

      Stripe Clearing (liability) ← Bank Account (asset)

  This is the inverse of PayoutPack. When a payout fails or is reversed,
  the bank account is credited (reduced) and clearing is debited (increased).

  ## Common Scenarios

  - Insufficient bank account funds
  - Bank account closed
  - ACH return/rejection
  - Compliance hold release reversal
  """

  @behaviour Backfill.Policies.Registry

  alias Backfill.Policies.DimensionExtractor
  import Backfill.MapUtils, only: [maybe_put: 3]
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
    payout_reversal_id = payout_reversal_id(canonical_version) || "Unknown"
    original_payout_id = original_payout_id(canonical_version)

    failure_code =
      get_in(canonical_version.payload, ["failure_code"]) ||
        get_in(canonical_version.payload, ["reversal_type"])

    memo_parts =
      [
        "Payout Reversal #{payout_reversal_id}",
        original_payout_id && "Original: #{original_payout_id}",
        failure_code && "Reason: #{failure_code}"
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" | ")

    {:ok,
     %{
       entry_date: entry_date(canonical_version),
       memo: memo_parts,
       status: :draft
     }}
  end

  defp build_journal_lines(canonical_version, account_map) do
    total = get_total_amount_with_fallback(canonical_version)

    # Stripe Clearing debit (funds returned to Stripe balance)
    clearing_line = %{
      account_id: get_in(account_map, ["stripe_clearing", :id]),
      debit_amount: total,
      credit_amount: nil,
      source_version_id: canonical_version.id,
      source_line_id: nil,
      dimensions: build_dimensions(canonical_version),
      memo: "Stripe Clearing - Payout Reversal",
      line_number: 1
    }

    # Bank Account credit (funds removed from bank)
    bank_line = %{
      account_id: get_in(account_map, ["bank", :id]),
      debit_amount: nil,
      credit_amount: total,
      source_version_id: canonical_version.id,
      source_line_id: nil,
      dimensions: build_dimensions(canonical_version),
      memo: "Bank Account - Payout Reversal",
      line_number: 2
    }

    {:ok, [clearing_line, bank_line]}
  end

  defp build_dimensions(canonical_version) do
    payout_reversal_id = get_in(canonical_version.payload, ["payout_reversal_id"])
    payout_id = get_in(canonical_version.payload, ["payout_id"])
    original_payout_id = get_in(canonical_version.payload, ["original_payout_id"])
    original_payout_source_id = get_in(canonical_version.payload, ["original_payout_source_id"])
    failure_code = get_in(canonical_version.payload, ["failure_code"])
    failure_message = get_in(canonical_version.payload, ["failure_message"])

    context =
      %{}
      |> maybe_put("payout_reversal_id", payout_reversal_id)
      |> maybe_put("payout_id", payout_id)
      |> maybe_put("original_payout_id", original_payout_id)
      |> maybe_put("original_payout_source_id", original_payout_source_id)
      |> maybe_put("failure_code", failure_code)
      |> maybe_put("failure_message", failure_message)

    DimensionExtractor.build_header_line_dimensions(canonical_version, context)
  end

  defp payout_reversal_id(canonical_version) do
    get_in(canonical_version.payload, ["payout_reversal_id"]) ||
      get_in(canonical_version.payload, ["payout_id"])
  end

  defp original_payout_id(canonical_version) do
    get_in(canonical_version.payload, ["original_payout_id"]) ||
      get_in(canonical_version.payload, ["original_payout_source_id"])
  end
end
