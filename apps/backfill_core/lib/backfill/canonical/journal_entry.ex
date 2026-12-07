# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.JournalEntry do
  @moduledoc """
  Canonical representation for user-authored and imported journal entries.

  This is the contract-facing shape. The persistent ledger resource remains
  `Backfill.Resources.Finance.JournalEntry`.
  """

  alias Backfill.Canonical.Document, as: CanonicalDoc
  alias Backfill.Canonical.JournalEntry.Line

  defstruct [
    :id,
    :source_id,
    :source_system,
    :connection_id,
    :entry_number,
    :entry_date,
    :document_date,
    :effective_date,
    :posting_period,
    :status,
    :approval_status,
    :memo,
    :reverses_entry_id,
    :currency,
    :functional_currency,
    :primary_transaction_currency,
    :rate_date,
    :rate_provenance,
    :currency_schema_version,
    :currency_conversion_status,
    lines: [],
    dimensions: %{},
    metadata: %{}
  ]

  @type t :: %__MODULE__{
          id: String.t() | nil,
          source_id: String.t() | nil,
          source_system: String.t() | nil,
          connection_id: String.t() | nil,
          entry_number: String.t() | nil,
          entry_date: Date.t() | nil,
          document_date: Date.t() | nil,
          effective_date: Date.t() | nil,
          posting_period: String.t() | nil,
          status: String.t() | nil,
          approval_status: String.t() | nil,
          memo: String.t() | nil,
          reverses_entry_id: String.t() | nil,
          currency: String.t() | nil,
          functional_currency: String.t() | nil,
          primary_transaction_currency: String.t() | nil,
          rate_date: Date.t() | nil,
          rate_provenance: map() | nil,
          currency_schema_version: integer() | nil,
          currency_conversion_status: atom() | String.t() | nil,
          lines: [Line.t()],
          dimensions: map(),
          metadata: map()
        }

  @doc """
  Transforms a validated payload into canonical journal entry representation.
  """
  def from_payload(payload) do
    lines =
      payload
      |> Map.get(:lines, [])
      |> List.wrap()
      |> Enum.with_index(1)
      |> Enum.map(fn {line, index} -> canonical_line(line, index) end)

    %__MODULE__{
      id: Map.get(payload, :id),
      source_id: source_id(payload),
      source_system: Map.get(payload, :source_system) || "api",
      connection_id: Map.get(payload, :connection_id),
      entry_number: Map.get(payload, :entry_number),
      entry_date: Map.get(payload, :entry_date),
      document_date: Map.get(payload, :document_date),
      effective_date: Map.get(payload, :effective_date),
      posting_period: Map.get(payload, :posting_period),
      status: Map.get(payload, :status) || "draft",
      approval_status: Map.get(payload, :approval_status) || "draft",
      memo: Map.get(payload, :memo),
      reverses_entry_id: Map.get(payload, :reverses_entry_id),
      currency: Map.get(payload, :currency),
      functional_currency: Map.get(payload, :functional_currency),
      primary_transaction_currency: Map.get(payload, :primary_transaction_currency),
      rate_date: Map.get(payload, :rate_date),
      rate_provenance: Map.get(payload, :rate_provenance),
      currency_schema_version: Map.get(payload, :currency_schema_version),
      currency_conversion_status: Map.get(payload, :currency_conversion_status),
      lines: lines,
      dimensions: Map.get(payload, :dimensions, %{}) || %{},
      metadata: Map.get(payload, :metadata, %{}) || %{}
    }
  end

  @doc """
  Converts the canonical struct into a deeply string-keyed, serialization friendly map.
  """
  def to_map(%__MODULE__{} = canonical) do
    CanonicalDoc.to_serializable_map(canonical)
  end

  defp source_id(payload) do
    Map.get(payload, :source_id) ||
      Map.get(payload, :journal_entry_id) ||
      Map.get(payload, :entry_number) ||
      Map.get(payload, :id)
  end

  defp canonical_line(line, index) do
    %Line{
      line_number: index,
      line_ref:
        CanonicalDoc.get_field(line, :line_ref) || CanonicalDoc.get_field(line, :source_line_id),
      account_id: CanonicalDoc.get_field(line, :account_id),
      account_code: CanonicalDoc.get_field(line, :account_code),
      debit_amount: decimal_or_nil(CanonicalDoc.get_field(line, :debit_amount)),
      credit_amount: decimal_or_nil(CanonicalDoc.get_field(line, :credit_amount)),
      transaction_currency: CanonicalDoc.get_field(line, :transaction_currency),
      transaction_debit_amount:
        decimal_or_nil(CanonicalDoc.get_field(line, :transaction_debit_amount)),
      transaction_credit_amount:
        decimal_or_nil(CanonicalDoc.get_field(line, :transaction_credit_amount)),
      functional_currency: CanonicalDoc.get_field(line, :functional_currency),
      functional_debit_amount:
        decimal_or_nil(CanonicalDoc.get_field(line, :functional_debit_amount)),
      functional_credit_amount:
        decimal_or_nil(CanonicalDoc.get_field(line, :functional_credit_amount)),
      exchange_rate: decimal_or_nil(CanonicalDoc.get_field(line, :exchange_rate)),
      exchange_rate_date: CanonicalDoc.get_field(line, :exchange_rate_date),
      exchange_rate_source: CanonicalDoc.get_field(line, :exchange_rate_source),
      exchange_rate_metadata: CanonicalDoc.get_field(line, :exchange_rate_metadata),
      valuation_basis: CanonicalDoc.get_field(line, :valuation_basis),
      description:
        CanonicalDoc.get_field(line, :description) || CanonicalDoc.get_field(line, :memo) ||
          CanonicalDoc.get_field(line, :line_memo),
      class_id: CanonicalDoc.get_field(line, :class_id),
      location_id: CanonicalDoc.get_field(line, :location_id),
      dimensions: CanonicalDoc.get_field(line, :dimensions, %{}) || %{},
      metadata: CanonicalDoc.get_field(line, :metadata, %{}) || %{}
    }
  end

  defp decimal_or_nil(nil), do: nil
  defp decimal_or_nil(""), do: nil
  defp decimal_or_nil(value), do: CanonicalDoc.parse_decimal(value)
end
