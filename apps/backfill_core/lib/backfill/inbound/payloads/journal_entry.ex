# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.JournalEntry do
  @moduledoc """
  Embedded schema for validating inbound journal entry payloads.

  Journal entry lines must use `account_id` as the authoritative account
  reference. `account_code` is accepted only as optional snapshot data.
  """

  use Ecto.Schema

  use Backfill.Inbound.Payloads.Base,
    cast: [
      :id,
      :journal_entry_id,
      :source_id,
      :connection_id,
      :source_system,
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
      :lines,
      :dimensions,
      :metadata
    ],
    required: [:entry_date, :lines],
    default_source_from: :journal_entry_id

  @statuses ~w(draft posted pending_reversal reversed superseded deleted)
  @approval_statuses ~w(draft pending_approval approved rejected void)

  @primary_key false
  embedded_schema do
    field(:id, :string)
    field(:journal_entry_id, :string)
    field(:source_id, :string)
    field(:connection_id, :string)
    field(:source_system, :string)
    field(:entry_number, :string)
    field(:entry_date, :date)
    field(:document_date, :date)
    field(:effective_date, :date)
    field(:posting_period, :string)
    field(:status, :string)
    field(:approval_status, :string)
    field(:memo, :string)
    field(:reverses_entry_id, :string)
    field(:currency, :string)
    field(:functional_currency, :string)
    field(:primary_transaction_currency, :string)
    field(:rate_date, :date)
    field(:rate_provenance, :map)
    field(:currency_schema_version, :integer)
    field(:currency_conversion_status, :string)
    field(:lines, {:array, :map}, default: [])
    field(:dimensions, :map, default: %{})
    field(:metadata, :map, default: %{})
  end

  def after_base_changeset(changeset) do
    changeset
    |> put_default(:source_system, "api")
    |> put_default(:status, "draft")
    |> put_default(:approval_status, "draft")
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:approval_status, @approval_statuses)
    |> validate_lines()
  end

  defp put_default(changeset, field, value) do
    if get_field(changeset, field) in [nil, ""] do
      put_change(changeset, field, value)
    else
      changeset
    end
  end

  defp validate_lines(changeset) do
    case line_totals(get_field(changeset, :lines)) do
      {:ok, debit_total, credit_total} ->
        if Decimal.equal?(debit_total, credit_total) and Decimal.gt?(debit_total, 0) do
          changeset
        else
          add_error(
            changeset,
            :lines,
            "must balance debits and credits and have a non-zero total"
          )
        end

      {:error, message} ->
        add_error(changeset, :lines, message)
    end
  end

  defp line_totals(lines) when is_list(lines) and length(lines) >= 2 do
    lines
    |> Enum.with_index(1)
    |> Enum.reduce_while({Decimal.new(0), Decimal.new(0)}, fn {line, index}, {debits, credits} ->
      with :ok <- validate_account_id(line, index),
           {:ok, debit} <- parse_line_decimal(line, "debit_amount", index),
           {:ok, credit} <- parse_line_decimal(line, "credit_amount", index),
           :ok <- validate_debit_credit(debit, credit, index) do
        {:cont,
         {Decimal.add(debits, debit || Decimal.new(0)),
          Decimal.add(credits, credit || Decimal.new(0))}}
      else
        {:error, message} -> {:halt, {:error, message}}
      end
    end)
    |> case do
      {:error, message} -> {:error, message}
      {debits, credits} -> {:ok, debits, credits}
    end
  end

  defp line_totals(lines) when is_list(lines), do: {:error, "must include at least two lines"}
  defp line_totals(_lines), do: {:error, "must be a list of journal entry lines"}

  defp validate_account_id(line, index) when is_map(line) do
    case Map.get(line, "account_id") || Map.get(line, :account_id) do
      value when is_binary(value) and value != "" -> :ok
      _ -> {:error, "line #{index} must include account_id"}
    end
  end

  defp validate_account_id(_line, index), do: {:error, "line #{index} must be a map"}

  defp parse_line_decimal(line, field, index) do
    case Map.get(line, field) || Map.get(line, line_amount_key(field)) do
      nil -> {:ok, nil}
      "" -> {:ok, nil}
      %Decimal{} = value -> {:ok, value}
      value when is_integer(value) -> {:ok, Decimal.new(value)}
      value when is_float(value) -> {:ok, Decimal.from_float(value)}
      value when is_binary(value) -> parse_decimal_string(value, field, index)
      _ -> {:error, "line #{index} has invalid #{field}"}
    end
  end

  defp line_amount_key("debit_amount"), do: :debit_amount
  defp line_amount_key("credit_amount"), do: :credit_amount

  defp parse_decimal_string(value, field, index) do
    case Decimal.parse(value) do
      {%Decimal{} = decimal, ""} -> {:ok, decimal}
      _ -> {:error, "line #{index} has invalid #{field}"}
    end
  end

  defp validate_debit_credit(debit, credit, index) do
    debit_positive? = debit && Decimal.gt?(debit, 0)
    credit_positive? = credit && Decimal.gt?(credit, 0)

    cond do
      (debit && Decimal.lt?(debit, 0)) || (credit && Decimal.lt?(credit, 0)) ->
        {:error, "line #{index} amounts must not be negative"}

      debit_positive? == credit_positive? ->
        {:error, "line #{index} must include either debit_amount or credit_amount"}

      true ->
        :ok
    end
  end
end
