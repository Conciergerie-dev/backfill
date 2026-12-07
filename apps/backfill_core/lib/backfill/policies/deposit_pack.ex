# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.DepositPack do
  @moduledoc """
  Policy Pack to transform deposit canonical documents into journal entries.

  Only processes "other" type deposit lines (manual "add funds to this deposit"
  entries). Payment and sales_receipt lines are skipped — they have their own
  documents and journal entries created by PaymentPack / SalesReceiptPack.

  For each "other" line:
  - **Debit** the deposit-to bank account (money coming in)
  - **Credit** the other-funds line's account_id (income/equity/other posting account)

  If a deposit has no "other" lines, returns `{:ok, :no_lines}` (no JE needed).
  """

  @behaviour Backfill.Policies.Registry

  import Backfill.Policies.PackHelpers, except: [validate_canonical: 1]

  alias Backfill.Policies.DimensionExtractor
  alias Backfill.Policies.Error.ValidationError
  alias Decimal, as: D

  @impl true
  def execute(canonical_version, config) do
    with :ok <- validate_canonical(canonical_version),
         {:ok, account_map} <- resolve_account_codes(config),
         other_lines <- get_other_lines(canonical_version) do
      if other_lines == [] do
        {:ok, :no_lines}
      else
        with :ok <- validate_other_lines(other_lines),
             {:ok, entry_attrs} <- build_journal_entry(canonical_version, other_lines),
             {:ok, lines} <- build_journal_lines(canonical_version, other_lines, account_map),
             :ok <- validate_balance(lines) do
          {:ok,
           %{
             entry: entry_attrs,
             lines: declare_valuation_with_residual(lines, canonical_version, config)
           }}
        end
      end
    end
  end

  defp validate_canonical(%{currency: currency}) when not is_nil(currency), do: :ok

  defp validate_canonical(_canonical_version) do
    raise ValidationError,
      message: "Missing required fields: [:currency]",
      context: %{missing_fields: [:currency]}
  end

  defp resolve_account_codes(config) do
    map = validate_account_map(config)
    validate_required_slots(map, ["cash"])
  end

  # Extract only "other" type lines from the deposit payload.
  # Payment and sales_receipt lines have their own JEs via PaymentPack/SalesReceiptPack.
  defp get_other_lines(canonical_version) do
    line_items =
      get_in(canonical_version.payload, ["lines"]) ||
        get_in(canonical_version.payload, ["line_items"]) || []

    Enum.filter(line_items, fn line ->
      get_field(line, "source_document_type") == "other"
    end)
  end

  defp validate_other_lines(lines) do
    missing =
      lines
      |> Enum.with_index(1)
      |> Enum.filter(fn {line, _idx} ->
        account_id = get_field(line, "account_id")
        is_nil(account_id) or account_id == ""
      end)

    if missing == [] do
      :ok
    else
      line_numbers = Enum.map(missing, fn {_line, idx} -> idx end)

      raise ValidationError,
        message: "Missing account_id posting account on other lines: #{inspect(line_numbers)}",
        context: %{missing_account_lines: line_numbers}
    end
  end

  defp build_journal_entry(canonical_version, other_lines) do
    entry_date = resolve_entry_date(canonical_version)

    descriptions =
      other_lines
      |> Enum.map(&get_field(&1, "description"))
      |> Enum.reject(&(is_nil(&1) or &1 == ""))

    memo =
      case descriptions do
        [] -> "Deposit - Other Funds"
        descs -> "Deposit - " <> Enum.join(descs, "; ")
      end

    {:ok,
     %{
       entry_date: entry_date,
       memo: memo,
       status: :draft
     }}
  end

  defp resolve_entry_date(canonical_version) do
    case parse_date(get_in(canonical_version.payload, ["deposit_date"])) do
      %Date{} = date ->
        date

      _ ->
        entry_date(canonical_version)
    end
  end

  defp build_journal_lines(canonical_version, other_lines, account_map) do
    deposit_account_id = resolve_deposit_account(canonical_version, account_map)

    # Build credit lines for each "other" line (crediting income/equity account)
    credit_lines =
      other_lines
      |> Enum.with_index(1)
      |> Enum.map(fn {line, idx} ->
        amount = to_decimal(get_field(line, "amount"))
        account_id = get_field(line, "account_id")
        description = get_field(line, "description")

        %{
          account_id: account_id,
          debit_amount: nil,
          credit_amount: amount,
          source_version_id: canonical_version.id,
          source_line_id: get_field(line, "line_ref"),
          dimensions: build_dimensions(canonical_version),
          memo: description || "Other Funds",
          line_number: idx
        }
      end)

    # Debit line for bank account (total of all other lines)
    total =
      credit_lines
      |> Enum.map(& &1.credit_amount)
      |> Enum.reject(&is_nil/1)
      |> Enum.reduce(D.new("0"), &D.add/2)

    debit_line = %{
      account_id: deposit_account_id,
      debit_amount: total,
      credit_amount: nil,
      source_version_id: canonical_version.id,
      source_line_id: nil,
      dimensions: build_dimensions(canonical_version),
      memo: "Deposit to Bank",
      line_number: length(credit_lines) + 1
    }

    {:ok, credit_lines ++ [debit_line]}
  end

  # Resolve the bank account: prefer deposit_to_account_id from payload, fall back to cash slot
  defp resolve_deposit_account(canonical_version, account_map) do
    payload = canonical_version.payload || %{}

    case non_empty(payload["deposit_to_account_id"]) do
      id when is_binary(id) -> id
      _ -> get_in(account_map, ["cash", :id])
    end
  end

  defp non_empty(id) when is_binary(id) and id != "", do: id
  defp non_empty(_), do: nil

  defp build_dimensions(canonical_version) do
    DimensionExtractor.build_header_line_dimensions(canonical_version, %{})
  end

  # Custom to_decimal (no field_name, returns D.new("0") instead of raising)
  defp to_decimal(%Decimal{} = d), do: d

  defp to_decimal(value) when is_binary(value) do
    case D.parse(value) do
      {d, _} -> d
      _ -> D.new("0")
    end
  end

  defp to_decimal(value) when is_number(value), do: D.from_float(value)
  defp to_decimal(_), do: D.new("0")

  defp get_field(map, key) when is_map(map) do
    Map.get(map, key) || Map.get(map, String.to_existing_atom(key))
  rescue
    ArgumentError -> Map.get(map, key)
  end
end
