# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.DisputePack do
  @moduledoc """
  Policy Pack to transform Stripe dispute documents into journal entries.

  Creates balanced journal entries for charge disputes/chargebacks:
  - Dispute Expense debit OR AR debit (if recoverable)
  - Stripe Clearing credit

  Disputes represent customer chargebacks where funds are returned to the
  cardholder. Depending on the dispute outcome:
  - Lost dispute: Expense the full amount
  - Won dispute: Reverse the original entry (handled by separate won event)

  ## Account Flow (Lost Dispute)

      Dispute Expense (expense) ← Stripe Clearing (liability)

  ## Account Flow (Recoverable/Pending)

      AR - Disputes (asset) ← Stripe Clearing (liability)

  The dispute expense is debited (increased) and clearing is credited (reduced)
  as funds are withheld by Stripe for the dispute.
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

  # Validate that required slots have accounts assigned.
  # Uses account_map which has both id and code for each slot.
  defp resolve_account_codes(config) do
    map = validate_account_map(config)
    validate_required_slots(map, ["dispute_expense", "stripe_clearing"])
  end

  defp build_journal_entry(canonical_version, _account_map) do
    {:ok,
     %{
       entry_date: entry_date(canonical_version),
       memo:
         "Stripe Dispute #{get_in(canonical_version.payload, ["dispute_id"]) || "Unknown"} - #{get_in(canonical_version.payload, ["reason"]) || "dispute"}",
       status: :draft
     }}
  end

  defp build_journal_lines(canonical_version, account_map) do
    total = get_total_amount_with_fallback(canonical_version)
    status = get_in(canonical_version.payload, ["status"]) || "lost"

    # Determine debit account based on dispute status
    debit_account_id =
      case status do
        s when s in ["won", "warning_closed"] ->
          # Dispute won - use AR if recoverable, otherwise use dispute_expense
          get_in(account_map, ["ar", :id]) || get_in(account_map, ["dispute_expense", :id])

        _ ->
          # Lost or pending - expense it
          get_in(account_map, ["dispute_expense", :id])
      end

    # Debit line (expense or AR)
    debit_line = %{
      account_id: debit_account_id,
      debit_amount: total,
      credit_amount: nil,
      source_version_id: canonical_version.id,
      source_line_id: nil,
      dimensions: build_dimensions(canonical_version),
      memo: "Dispute #{status}",
      line_number: 1
    }

    # Stripe Clearing credit line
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

    {:ok, [debit_line, clearing_line]}
  end

  defp build_dimensions(canonical_version) do
    dispute_id = get_in(canonical_version.payload, ["dispute_id"])
    charge_id = get_in(canonical_version.payload, ["charge_id"])
    reason = get_in(canonical_version.payload, ["reason"])

    context =
      %{}
      |> maybe_put("dispute_id", dispute_id)
      |> maybe_put("charge_id", charge_id)
      |> maybe_put("dispute_reason", reason)

    DimensionExtractor.build_header_line_dimensions(canonical_version, context)
  end
end
