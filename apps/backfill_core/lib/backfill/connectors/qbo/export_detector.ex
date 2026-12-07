# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Qbo.ExportDetector do
  @moduledoc """
  Detects QBO export file types from column headers.

  QBO exports have specific column patterns that identify the document type:
  - Journal Entry: `Num`, `Date`, `Account`, `Debit`, `Credit`, `Memo`
  - Invoice/Payment: `Transaction Type`, `Num`, `Date`, `Customer`, `Amount`
  - Expense: `Date`, `Account`, `Amount`, `Vendor`, `Memo`
  - Bill: `Date`, `Vendor`, `Amount`, `Due Date`, `Account`
  - Bank Transaction: `Date`, `Description`, `Amount`, `Balance`

  ## Usage

      # Detect from headers
      {:ok, :journal_entry, %{confidence: :high}} = ExportDetector.detect(headers)

      # Detect from file
      {:ok, :invoice, %{confidence: :medium}} = ExportDetector.detect_file("/path/to/file.xlsx")
  """

  alias Backfill.Connectors.Spreadsheet.Parser

  @type export_type :: :journal_entry | :invoice | :expense | :bill | :bank_transaction | :unknown
  @type confidence :: :high | :medium | :low
  @type detection_result ::
          {:ok, export_type(), %{confidence: confidence(), matched_columns: [String.t()]}}

  # Column patterns for each QBO export type
  # Order matters: more specific patterns should come first

  @journal_entry_required ~w(num date account)
  @journal_entry_optional ~w(debit credit memo name description class)

  @invoice_required ["transaction type", "date"]
  @invoice_optional ["num", "customer", "amount", "balance", "due date", "terms", "memo"]

  @expense_required ~w(date amount)
  @expense_optional ["account", "vendor", "memo", "payment account", "category", "payee"]

  @bill_required ~w(date vendor amount)
  @bill_optional ["due date", "account", "memo", "bill no"]

  @bank_transaction_required ~w(date amount)
  @bank_transaction_optional ["description", "balance", "type", "category", "check no"]

  @doc """
  Detect QBO export type from column headers.

  Returns `{:ok, type, metadata}` with the detected type and confidence level.
  """
  @spec detect([String.t()]) :: detection_result()
  def detect(headers) when is_list(headers) do
    normalized = normalize_headers(headers)

    # Try each detector in order of specificity
    [
      {:journal_entry, @journal_entry_required, @journal_entry_optional},
      {:invoice, @invoice_required, @invoice_optional},
      {:bill, @bill_required, @bill_optional},
      {:expense, @expense_required, @expense_optional},
      {:bank_transaction, @bank_transaction_required, @bank_transaction_optional}
    ]
    |> Enum.map(fn {type, required, optional} ->
      score_match(type, normalized, required, optional)
    end)
    |> Enum.max_by(fn {_type, score, _matched} -> score end)
    |> case do
      {type, score, matched} when score > 0 ->
        confidence = score_to_confidence(score, length(matched))
        {:ok, type, %{confidence: confidence, matched_columns: matched}}

      _ ->
        {:ok, :unknown, %{confidence: :low, matched_columns: []}}
    end
  end

  @doc """
  Detect QBO export type from a file path or binary content.

  Uses the Spreadsheet.Parser to extract headers, then detects the type.
  """
  @spec detect_file(String.t() | binary(), keyword()) :: detection_result()
  def detect_file(input, opts \\ []) do
    case Parser.preview(input, Keyword.merge([limit: 1], opts)) do
      {headers, _rows} when headers != [] ->
        detect(headers)

      _ ->
        {:ok, :unknown, %{confidence: :low, matched_columns: []}}
    end
  end

  @doc """
  Check if headers match a specific QBO export type.
  """
  @spec matches_type?([String.t()], export_type()) :: boolean()
  def matches_type?(headers, type) do
    case detect(headers) do
      {:ok, ^type, %{confidence: confidence}} when confidence in [:high, :medium] ->
        true

      _ ->
        false
    end
  end

  @doc """
  Get expected column patterns for a QBO export type.

  Returns `{required_columns, optional_columns}`.
  """
  @spec column_patterns(export_type()) :: {[String.t()], [String.t()]}
  def column_patterns(:journal_entry), do: {@journal_entry_required, @journal_entry_optional}
  def column_patterns(:invoice), do: {@invoice_required, @invoice_optional}
  def column_patterns(:expense), do: {@expense_required, @expense_optional}
  def column_patterns(:bill), do: {@bill_required, @bill_optional}

  def column_patterns(:bank_transaction),
    do: {@bank_transaction_required, @bank_transaction_optional}

  def column_patterns(_), do: {[], []}

  @doc """
  Human-readable name for export type.
  """
  @spec type_label(export_type()) :: String.t()
  def type_label(:journal_entry), do: "Journal Entry"
  def type_label(:invoice), do: "Invoice / Payment"
  def type_label(:expense), do: "Expense"
  def type_label(:bill), do: "Bill"
  def type_label(:bank_transaction), do: "Bank Transaction"
  def type_label(:unknown), do: "Unknown"

  # Private functions
  # -----------------

  defp normalize_headers(headers) do
    headers
    |> Enum.map(&normalize_header/1)
    |> MapSet.new()
  end

  defp normalize_header(header) when is_binary(header) do
    header
    |> String.downcase()
    |> String.trim()
    |> String.replace(~r/[_\-]+/, " ")
  end

  defp normalize_header(header), do: to_string(header) |> normalize_header()

  defp score_match(type, header_set, required, optional) do
    required_matches = count_matches(header_set, required)
    optional_matches = count_matches(header_set, optional)

    # All required columns must match
    if required_matches == length(required) do
      # Score: required matches * 10 + optional matches * 2
      score = required_matches * 10 + optional_matches * 2

      # Add bonus for type-specific unique columns
      score = score + type_bonus(type, header_set)

      matched = find_matched_columns(header_set, required ++ optional)
      {type, score, matched}
    else
      {type, 0, []}
    end
  end

  defp count_matches(header_set, patterns) do
    Enum.count(patterns, fn pattern ->
      MapSet.member?(header_set, pattern) or fuzzy_match?(header_set, pattern)
    end)
  end

  defp fuzzy_match?(header_set, pattern) do
    Enum.any?(header_set, fn header ->
      String.contains?(header, pattern) or String.contains?(pattern, header)
    end)
  end

  defp find_matched_columns(header_set, patterns) do
    Enum.filter(patterns, fn pattern ->
      MapSet.member?(header_set, pattern) or fuzzy_match?(header_set, pattern)
    end)
  end

  # Type-specific bonuses for unique identifying columns
  defp type_bonus(:journal_entry, header_set) do
    cond do
      MapSet.member?(header_set, "debit") and MapSet.member?(header_set, "credit") -> 15
      MapSet.member?(header_set, "debit") or MapSet.member?(header_set, "credit") -> 8
      true -> 0
    end
  end

  defp type_bonus(:invoice, header_set) do
    cond do
      MapSet.member?(header_set, "transaction type") -> 15
      MapSet.member?(header_set, "customer") -> 5
      true -> 0
    end
  end

  defp type_bonus(:bill, header_set) do
    cond do
      MapSet.member?(header_set, "vendor") and MapSet.member?(header_set, "due date") -> 10
      MapSet.member?(header_set, "bill no") -> 8
      true -> 0
    end
  end

  defp type_bonus(:expense, header_set) do
    cond do
      MapSet.member?(header_set, "payment account") -> 10
      MapSet.member?(header_set, "payee") -> 5
      true -> 0
    end
  end

  defp type_bonus(:bank_transaction, header_set) do
    cond do
      MapSet.member?(header_set, "balance") and MapSet.member?(header_set, "description") -> 10
      MapSet.member?(header_set, "check no") -> 5
      true -> 0
    end
  end

  defp type_bonus(_, _), do: 0

  defp score_to_confidence(score, matched_count) when score >= 30 and matched_count >= 4,
    do: :high

  defp score_to_confidence(score, matched_count) when score >= 20 or matched_count >= 3,
    do: :medium

  defp score_to_confidence(_, _), do: :low
end
