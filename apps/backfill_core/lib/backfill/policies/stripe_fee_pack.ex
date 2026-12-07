# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.StripeFeePack do
  @moduledoc """
  Policy Pack to transform Stripe fee documents into journal entries.

  Creates balanced journal entries for Stripe processing fees:
  - Fee Expense debit for fee amount
  - Stripe Clearing credit for fee amount

  Stripe fees are deducted from the clearing account as an operating expense.
  This includes processing fees, subscription fees, and other Stripe charges.

  ## Account Flow

      Fee Expense (expense) <- Stripe Clearing (liability)

  The expense is debited (increased) and the clearing account is credited
  (reduced) as fees are assessed.
  """

  @behaviour Backfill.Policies.Registry

  alias Backfill.Policies.DimensionExtractor

  import Backfill.MapUtils, only: [maybe_put: 3]
  import Backfill.Policies.PackHelpers

  @fee_type_labels %{
    "processing" => "Processing",
    "subscription" => "Subscription",
    "platform" => "Platform",
    "connect" => "Connect",
    "radar" => "Radar",
    "billing" => "Billing",
    "terminal" => "Terminal",
    "atlas" => "Atlas",
    "sigma" => "Sigma",
    "invoicing" => "Invoicing",
    "tax" => "Tax"
  }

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
    validate_required_slots(map, ["stripe_fees", "stripe_clearing"])
  end

  defp build_journal_entry(canonical_version, _account_map) do
    entry_date = entry_date(canonical_version)

    fee_type = get_fee_type(canonical_version)
    fee_id = fee_id(canonical_version) || "Unknown"

    {:ok,
     %{
       entry_date: entry_date,
       memo: "Stripe #{fee_type} Fee #{fee_id}",
       status: :draft
     }}
  end

  defp build_journal_lines(canonical_version, account_map) do
    total = canonical_version |> get_total_amount_with_fallback() |> Decimal.abs()

    # Fee Expense debit line (increase expense)
    expense_line = %{
      account_id: get_in(account_map, ["stripe_fees", :id]),
      debit_amount: total,
      credit_amount: nil,
      source_version_id: canonical_version.id,
      source_line_id: nil,
      dimensions: build_dimensions(canonical_version),
      memo: "Stripe Processing Fee",
      line_number: 1
    }

    # Stripe Clearing credit line (reduce clearing)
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

    {:ok, [expense_line, clearing_line]}
  end

  defp get_fee_type(canonical_version) do
    Map.get(@fee_type_labels, get_in(canonical_version.payload, ["fee_type"]), "Processing")
  end

  defp build_dimensions(canonical_version) do
    stripe_fee_id = get_in(canonical_version.payload, ["stripe_fee_id"])
    fee_id = fee_id(canonical_version)
    fee_type = get_in(canonical_version.payload, ["fee_type"])

    context =
      %{}
      |> maybe_put("fee_id", fee_id)
      |> maybe_put("stripe_fee_id", stripe_fee_id)
      |> maybe_put("fee_type", fee_type)

    DimensionExtractor.build_header_line_dimensions(canonical_version, context)
  end

  defp fee_id(canonical_version) do
    get_in(canonical_version.payload, ["fee_id"]) ||
      get_in(canonical_version.payload, ["stripe_fee_id"]) ||
      get_in(canonical_version.payload, ["balance_transaction_id"])
  end
end
