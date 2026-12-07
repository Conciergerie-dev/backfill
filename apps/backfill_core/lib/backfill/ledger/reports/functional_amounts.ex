# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.FunctionalAmounts do
  @moduledoc """
  Functional-currency valuation lookups shared by document-based analytics.

  Posted journal lines are authoritative. A native amount is used only for a
  verified same-currency compatibility row; unresolved foreign rows fail closed.
  """

  import Ecto.Query

  alias Backfill.Ledger.Reports.CurrencyGuard
  alias Backfill.Money.Currency
  alias Backfill.Resources.Finance.{JournalEntry, JournalEntryLine}

  @active_statuses [:posted, :pending_reversal]
  @resolved_statuses [:complete, :not_required]

  def by_version_query(tenant_id) do
    from(je in JournalEntry,
      inner_join: line in JournalEntryLine,
      on: line.journal_entry_id == je.id and line.tenant_id == ^tenant_id,
      where: je.tenant_id == ^tenant_id,
      where: je.status in ^@active_statuses,
      where: je.currency_conversion_status in ^@resolved_statuses,
      where: is_nil(je.reverses_entry_id),
      where: not is_nil(je.canonical_document_version_id),
      group_by: je.canonical_document_version_id,
      select: %{
        version_id: je.canonical_document_version_id,
        functional_amount:
          sum(
            fragment(
              "COALESCE(?, 0)",
              line.functional_debit_amount
            )
          )
      }
    )
  end

  def by_source_line_query(tenant_id) do
    from(je in JournalEntry,
      inner_join: line in JournalEntryLine,
      on: line.journal_entry_id == je.id and line.tenant_id == ^tenant_id,
      where: je.tenant_id == ^tenant_id,
      where: je.status in ^@active_statuses,
      where: je.currency_conversion_status in ^@resolved_statuses,
      where: is_nil(je.reverses_entry_id),
      where: not is_nil(line.source_version_id),
      where: not is_nil(line.source_line_id),
      group_by: [line.source_version_id, line.source_line_id],
      select: %{
        version_id: line.source_version_id,
        source_line_id: line.source_line_id,
        functional_amount:
          sum(
            fragment(
              "COALESCE(?, 0) - COALESCE(?, 0)",
              line.functional_credit_amount,
              line.functional_debit_amount
            )
          )
      }
    )
  end

  def resolve!(row, functional_currency, report) do
    case Map.get(row, :functional_amount) do
      %Decimal{} = amount ->
        amount

      amount when is_integer(amount) ->
        Decimal.new(amount)

      _missing ->
        native_currency = Map.get(row, :currency)
        functional_currency = Currency.normalize_code!(functional_currency)

        if Currency.normalize_code(native_currency) == {:ok, functional_currency} do
          Backfill.Telemetry.currency_event(:compatibility_default_used, %{
            report: report,
            currency: functional_currency,
            source: "verified_same_currency_report_row"
          })

          decimal(Map.get(row, :native_amount))
        else
          CurrencyGuard.ensure_only!(functional_currency, [native_currency], report)
        end
    end
  end

  def totals_by_currency(rows, amount_field) do
    Enum.reduce(rows, %{}, fn row, totals ->
      currency =
        case Currency.normalize_code(Map.get(row, :currency)) do
          {:ok, code} -> code
          {:error, _error} -> "Unknown"
        end

      Map.update(totals, currency, decimal(Map.get(row, amount_field)), fn total ->
        Decimal.add(total, decimal(Map.get(row, amount_field)))
      end)
    end)
  end

  defp decimal(%Decimal{} = amount), do: amount
  defp decimal(nil), do: Decimal.new(0)
  defp decimal(amount), do: Decimal.new(amount)
end
