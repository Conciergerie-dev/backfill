# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.SettlementPolicyLines do
  @moduledoc """
  Builds per-allocation cash, control-account, and realized-FX policy lines.

  Each group carries the same immutable settlement snapshot so later reversals and
  audits can reproduce the exact carrying relief and rate provenance.
  """

  alias Backfill.Finance.{SettlementAdjustment, SettlementAllocation}
  alias Backfill.Money.Currency
  alias Backfill.Policies.Error.ValidationError

  @spec build(:ar | :ap, Ash.Resource.record(), map(), map(), map()) ::
          :legacy | {:ok, [map()]} | {:error, map()}
  def build(kind, canonical_version, account_map, config, dimensions) do
    allocations = get_in(canonical_version.payload || %{}, ["allocations"]) || []

    case allocation_mode(allocations) do
      :legacy when canonical_version.currency != config.functional_currency ->
        {:error,
         %{
           type: :foreign_settlement_requires_valuation_snapshots,
           settlement_currency: canonical_version.currency,
           functional_currency: config.functional_currency
         }}

      :legacy ->
        :legacy

      :mixed ->
        {:error, %{type: :mixed_settlement_allocation_modes}}

      :snapshot ->
        build_snapshot_lines(
          kind,
          allocations,
          canonical_version,
          account_map,
          config,
          dimensions
        )
    end
  end

  defp allocation_mode(allocations) do
    snapshot_count = Enum.count(allocations, &SettlementAllocation.snapshot?/1)

    cond do
      snapshot_count == 0 -> :legacy
      snapshot_count == length(allocations) -> :snapshot
      true -> :mixed
    end
  end

  defp build_snapshot_lines(kind, allocations, canonical_version, account_map, config, dimensions) do
    result =
      allocations
      |> Enum.with_index(1)
      |> Enum.reduce_while({:ok, [], []}, fn {allocation, index}, {:ok, lines, snapshots} ->
        case build_allocation_lines(
               kind,
               allocation,
               index,
               canonical_version,
               account_map,
               config,
               dimensions
             ) do
          {:ok, snapshot, snapshot_lines} ->
            {:cont, {:ok, lines ++ snapshot_lines, [snapshot | snapshots]}}

          {:error, reason} ->
            {:halt, {:error, reason}}
        end
      end)

    case result do
      {:ok, lines, snapshots} ->
        with :ok <- validate_settlement_total(snapshots, canonical_version) do
          {:ok,
           lines
           |> Enum.with_index(1)
           |> Enum.map(fn {line, index} -> Map.put(line, :line_number, index) end)}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp build_allocation_lines(
         kind,
         allocation,
         index,
         canonical_version,
         account_map,
         config,
         dimensions
       ) do
    context = %{
      tenant_id: config.tenant_id,
      functional_currency: config.functional_currency,
      settlement_currency: canonical_version.currency,
      settlement_date: settlement_date(canonical_version),
      canonical_version_id: canonical_version.id,
      allocation_index: index,
      document_id_field: document_id_field(kind)
    }

    with {:ok, snapshot} <- SettlementAllocation.build(kind, allocation, context) do
      case lines_for_snapshot(snapshot, canonical_version, account_map, dimensions) do
        {:ok, lines} -> {:ok, snapshot, lines}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp validate_settlement_total(snapshots, canonical_version) do
    settlement_total =
      Enum.reduce(snapshots, Decimal.new(0), fn snapshot, total ->
        Decimal.add(total, snapshot.settlement_amount)
      end)

    expected_total =
      canonical_version.total_amount
      |> Decimal.cast()
      |> case do
        {:ok, amount} -> Currency.round!(amount, canonical_version.currency)
        :error -> nil
      end

    actual_total = Currency.round!(settlement_total, canonical_version.currency)

    if expected_total && Decimal.equal?(actual_total, expected_total) do
      :ok
    else
      {:error,
       %{
         type: :settlement_allocation_total_mismatch,
         currency: canonical_version.currency,
         payment_total: decimal_string(expected_total),
         allocation_total: Decimal.to_string(actual_total)
       }}
    end
  end

  defp decimal_string(nil), do: nil
  defp decimal_string(decimal), do: Decimal.to_string(decimal)

  defp lines_for_snapshot(snapshot, canonical_version, account_map, dimensions) do
    with {:ok, cash_account_id} <- account_id(account_map, "cash"),
         {:ok, control_account_id} <- account_id(account_map, control_slot(snapshot.kind)),
         {:ok, fx_account_id} <- fx_account_id(account_map, snapshot.realized_fx_slot) do
      base_line = %{
        source_version_id: canonical_version.id,
        source_line_id: snapshot.allocation_key,
        dimensions: Map.put(dimensions, document_dimension(snapshot.kind), snapshot.document_id),
        metadata: %{
          settlement_allocation_key: snapshot.allocation_key,
          settlement_allocation: SettlementAllocation.metadata(snapshot)
        }
      }

      cash_line =
        base_line
        |> Map.merge(%{
          account_id: cash_account_id,
          transaction_currency: snapshot.settlement_currency,
          valuation_basis: :current,
          valuation_quote: snapshot.settlement_quote,
          memo: cash_memo(snapshot.kind)
        })
        |> put_side(cash_side(snapshot.kind), snapshot.settlement_amount, :transaction)

      control_line =
        base_line
        |> Map.merge(%{
          account_id: control_account_id,
          transaction_currency: snapshot.document_currency,
          functional_currency: snapshot.functional_currency,
          exchange_rate: snapshot.historical_rate,
          exchange_rate_date: snapshot.historical_rate_date,
          exchange_rate_source: snapshot.historical_rate_source,
          exchange_rate_metadata: snapshot.historical_rate_metadata,
          valuation_basis: :historical,
          memo: control_memo(snapshot.kind)
        })
        |> put_side(control_side(snapshot.kind), snapshot.document_amount, :transaction)
        |> put_side(control_side(snapshot.kind), snapshot.relieved_functional_amount, :functional)

      adjustment_lines =
        Enum.map(snapshot.operational_adjustments, &adjustment_line(&1, base_line))

      residual_lines =
        if snapshot.realized_fx_slot do
          [
            base_line
            |> Map.merge(%{
              account_id: fx_account_id,
              transaction_currency: snapshot.functional_currency,
              functional_currency: snapshot.functional_currency,
              valuation_basis: :functional_residual,
              memo: "Realized Foreign Exchange"
            })
            |> put_side(snapshot.realized_fx_side, snapshot.realized_fx_amount, :transaction)
          ]
        else
          []
        end

      {:ok, [cash_line, control_line] ++ adjustment_lines ++ residual_lines}
    end
  end

  defp adjustment_line(%SettlementAdjustment{} = adjustment, base_line) do
    base_line
    |> Map.merge(%{
      account_id: adjustment.account_id,
      transaction_currency: adjustment.transaction_currency,
      functional_currency: adjustment.functional_currency,
      exchange_rate: adjustment.exchange_rate,
      exchange_rate_date: adjustment.exchange_rate_date,
      exchange_rate_source: adjustment.exchange_rate_source,
      exchange_rate_metadata: adjustment.exchange_rate_metadata,
      valuation_basis: :historical,
      memo:
        adjustment.type |> Atom.to_string() |> String.replace("_", " ") |> String.capitalize(),
      metadata:
        base_line.metadata
        |> Map.put(:operational_adjustment, SettlementAdjustment.metadata(adjustment))
    })
    |> put_side(adjustment.side, adjustment.transaction_amount, :transaction)
    |> put_side(adjustment.side, adjustment.functional_amount, :functional)
  end

  defp put_side(line, :debit, amount, :transaction) do
    Map.merge(line, %{debit_amount: amount, credit_amount: nil, transaction_debit_amount: amount})
  end

  defp put_side(line, :credit, amount, :transaction) do
    Map.merge(line, %{debit_amount: nil, credit_amount: amount, transaction_credit_amount: amount})
  end

  defp put_side(line, :debit, amount, :functional),
    do: Map.put(line, :functional_debit_amount, amount)

  defp put_side(line, :credit, amount, :functional),
    do: Map.put(line, :functional_credit_amount, amount)

  defp account_id(account_map, slot) do
    case get_in(account_map, [slot, :id]) do
      id when is_binary(id) and id != "" -> {:ok, id}
      _id -> {:error, %{type: :missing_account_slot, slot: slot}}
    end
  end

  defp fx_account_id(_account_map, nil), do: {:ok, nil}
  defp fx_account_id(account_map, slot), do: account_id(account_map, Atom.to_string(slot))

  defp settlement_date(canonical_version) do
    canonical_version.effective_date || canonical_version.document_date ||
      raise ValidationError,
        message: "Missing required settlement accounting date",
        context: %{
          missing_fields: [:effective_date, :document_date],
          canonical_version: Map.take(canonical_version, [:id, :effective_date, :document_date])
        }
  end

  defp document_id_field(:ar), do: :invoice_id
  defp document_id_field(:ap), do: :bill_id
  defp document_dimension(:ar), do: "invoice_id"
  defp document_dimension(:ap), do: "bill_id"
  defp control_slot(:ar), do: "ar"
  defp control_slot(:ap), do: "ap"
  defp cash_side(:ar), do: :debit
  defp cash_side(:ap), do: :credit
  defp control_side(:ar), do: :credit
  defp control_side(:ap), do: :debit
  defp cash_memo(:ar), do: "Cash Receipt"
  defp cash_memo(:ap), do: "Cash Payment"
  defp control_memo(:ar), do: "Accounts Receivable"
  defp control_memo(:ap), do: "Accounts Payable"
end
