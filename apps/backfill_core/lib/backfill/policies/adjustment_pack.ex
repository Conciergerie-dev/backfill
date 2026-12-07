# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.AdjustmentPack do
  @moduledoc """
  Policy Pack to transform manual adjustment documents into journal entries.

  Creates balanced journal entries for various adjustment types:
  - Balance adjustments (AR/AP corrections)
  - Write-offs (bad debt expense)
  - Reclassifications (account corrections)
  - Accruals and deferrals

  ## Account Flow (Write-off Example)

      Bad Debt Expense (expense) <- AR (asset)

  ## Account Flow (Reclassification Example)

      Target Account <- Source Account

  The adjustment type determines which accounts are debited/credited.
  Positive amounts debit the adjustment account, negative amounts credit.
  """

  @behaviour Backfill.Policies.Registry

  alias Backfill.Policies.DimensionExtractor
  alias Backfill.Policies.Error.ConfigError
  alias Decimal, as: D

  import Backfill.MapUtils, only: [maybe_put: 3]
  import Backfill.Policies.PackHelpers

  @impl true
  def execute(canonical_version, config) do
    with :ok <- validate_canonical(canonical_version),
         {:ok, account_map} <- resolve_account_codes(canonical_version, config),
         {:ok, entry_attrs} <- build_journal_entry(canonical_version, account_map),
         {:ok, lines} <- build_journal_lines(canonical_version, account_map),
         :ok <- validate_balance(lines) do
      {:ok, %{entry: entry_attrs, lines: declare_valuation_basis(lines)}}
    end
  end

  # Adjustment type determines required accounts.
  # Uses account_map which has both id and code for each slot.
  defp resolve_account_codes(canonical_version, config) do
    map = validate_account_map(config)
    adjustment_type = get_adjustment_type(canonical_version)

    required =
      case adjustment_type do
        "write_off" -> ["bad_debt_expense", "ar"]
        "ar_adjustment" -> ["ar_adjustment", "ar"]
        "ap_adjustment" -> ["ap_adjustment", "ap"]
        "reclassification" -> ["source_account", "target_account"]
        _ -> ["adjustment", "clearing"]
      end

    missing =
      Enum.filter(required, fn slot ->
        case Map.get(map, slot) do
          %{id: id} when is_binary(id) -> false
          _ -> true
        end
      end)

    if Enum.empty?(missing) do
      {:ok, Map.put(map, :adjustment_type, adjustment_type)}
    else
      raise ConfigError,
        message:
          "Missing required slot assignments for #{adjustment_type}: #{inspect(missing)}. Assign accounts to these slots in Settings.",
        context: %{missing: missing, available: Map.keys(map), adjustment_type: adjustment_type}
    end
  end

  defp get_adjustment_type(canonical_version) do
    get_in(canonical_version.payload, ["adjustment_type"]) ||
      get_in(canonical_version.payload, ["type"]) ||
      "general"
  end

  defp build_journal_entry(canonical_version, account_map) do
    adjustment_id = get_in(canonical_version.payload, ["adjustment_id"]) || "Unknown"
    adjustment_type = account_map[:adjustment_type] || "adjustment"
    reason = get_in(canonical_version.payload, ["reason"]) || ""

    memo_parts =
      ["Adjustment #{adjustment_id}", adjustment_type, reason]
      |> Enum.reject(&(&1 == "" or is_nil(&1)))
      |> Enum.join(" - ")

    {:ok,
     %{
       entry_date: entry_date(canonical_version),
       memo: memo_parts,
       status: :draft
     }}
  end

  defp build_journal_lines(canonical_version, account_map) do
    total = get_total_amount_with_fallback(canonical_version)
    adjustment_type = account_map[:adjustment_type]
    is_negative = D.lt?(total, D.new("0"))
    abs_total = D.abs(total)

    {debit_account_id, credit_account_id} = get_accounts_for_type(adjustment_type, account_map)

    # If amount is negative, swap debit/credit
    {final_debit_id, final_credit_id} =
      if is_negative do
        {credit_account_id, debit_account_id}
      else
        {debit_account_id, credit_account_id}
      end

    # Debit line
    debit_line = %{
      account_id: final_debit_id,
      debit_amount: abs_total,
      credit_amount: nil,
      source_version_id: canonical_version.id,
      source_line_id: nil,
      dimensions: build_dimensions(canonical_version),
      memo: "Adjustment debit",
      line_number: 1
    }

    # Credit line
    credit_line = %{
      account_id: final_credit_id,
      debit_amount: nil,
      credit_amount: abs_total,
      source_version_id: canonical_version.id,
      source_line_id: nil,
      dimensions: build_dimensions(canonical_version),
      memo: "Adjustment credit",
      line_number: 2
    }

    {:ok, [debit_line, credit_line]}
  end

  defp get_accounts_for_type("write_off", account_map) do
    {get_in(account_map, ["bad_debt_expense", :id]), get_in(account_map, ["ar", :id])}
  end

  defp get_accounts_for_type("ar_adjustment", account_map) do
    {get_in(account_map, ["ar_adjustment", :id]), get_in(account_map, ["ar", :id])}
  end

  defp get_accounts_for_type("ap_adjustment", account_map) do
    {get_in(account_map, ["ap", :id]), get_in(account_map, ["ap_adjustment", :id])}
  end

  defp get_accounts_for_type("reclassification", account_map) do
    {get_in(account_map, ["target_account", :id]), get_in(account_map, ["source_account", :id])}
  end

  defp get_accounts_for_type(_, account_map) do
    {get_in(account_map, ["adjustment", :id]), get_in(account_map, ["clearing", :id])}
  end

  defp build_dimensions(canonical_version) do
    adjustment_id = get_in(canonical_version.payload, ["adjustment_id"])
    reference_id = get_in(canonical_version.payload, ["reference_id"])
    reason = get_in(canonical_version.payload, ["reason"])

    context =
      %{}
      |> maybe_put("adjustment_id", adjustment_id)
      |> maybe_put("reference_id", reference_id)
      |> maybe_put("reason", reason)

    DimensionExtractor.build_header_line_dimensions(canonical_version, context)
  end
end
