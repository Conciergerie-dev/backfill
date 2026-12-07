# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.TransferPack do
  @moduledoc """
  Policy Pack to transform Stripe Connect transfer documents into journal entries.

  Creates balanced journal entries for platform transfers to connected accounts:
  - Platform Clearing debit (funds moving out)
  - Connected Account Payable credit

  ## Account Flow

      Platform Clearing (liability) -> Connected Account Payable (liability)

  The platform clearing is debited (reduced) and connected payable is credited
  (increased) as funds are allocated to the connected account.

  ## Use Cases

  - Marketplace payouts to sellers
  - Platform fees distributed to sub-accounts
  - Revenue sharing between connected accounts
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
    validate_required_slots(map, ["platform_clearing", "connected_payable"])
  end

  defp build_journal_entry(canonical_version, _account_map) do
    entry_date = entry_date(canonical_version)

    transfer_id = get_in(canonical_version.payload, ["transfer_id"]) || "Unknown"
    destination = get_in(canonical_version.payload, ["destination"]) || "connected_account"

    {:ok,
     %{
       entry_date: entry_date,
       memo: "Stripe Transfer #{transfer_id} to #{destination}",
       status: :draft
     }}
  end

  defp build_journal_lines(canonical_version, account_map) do
    total = get_total_amount_with_fallback(canonical_version)

    # Platform Clearing debit (funds leaving platform)
    clearing_line = %{
      account_id: get_in(account_map, ["platform_clearing", :id]),
      debit_amount: total,
      credit_amount: nil,
      source_version_id: canonical_version.id,
      source_line_id: nil,
      dimensions: build_dimensions(canonical_version),
      memo: "Platform Clearing",
      line_number: 1
    }

    # Connected Account Payable credit (owed to connected account)
    payable_line = %{
      account_id: get_in(account_map, ["connected_payable", :id]),
      debit_amount: nil,
      credit_amount: total,
      source_version_id: canonical_version.id,
      source_line_id: nil,
      dimensions: build_dimensions(canonical_version),
      memo: "Connected Account Payable",
      line_number: 2
    }

    {:ok, [clearing_line, payable_line]}
  end

  defp build_dimensions(canonical_version) do
    transfer_id = get_in(canonical_version.payload, ["transfer_id"])
    destination = get_in(canonical_version.payload, ["destination"])
    source_transaction = get_in(canonical_version.payload, ["source_transaction"])

    context =
      %{}
      |> maybe_put("transfer_id", transfer_id)
      |> maybe_put("connected_account_id", destination)
      |> maybe_put("source_transaction", source_transaction)

    DimensionExtractor.build_header_line_dimensions(canonical_version, context)
  end
end
