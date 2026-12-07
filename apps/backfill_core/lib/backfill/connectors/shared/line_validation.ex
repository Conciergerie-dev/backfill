# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Shared.LineValidation do
  @moduledoc """
  Validation helpers for canonical lines.

  Called by transformers before returning to ensure line invariants are met.
  Validation issues are logged but don't fail the transformation (to avoid
  blocking data flow for edge cases).

  ## Invariants

  - All amounts are positive Decimals
  - Line types are valid
  - Tax lines have required metadata (tax_behavior)
  - line_refs are unique within a document
  - Line totals reconcile with document total (within rounding tolerance)

  ## Usage

      alias Backfill.Connectors.Shared.LineValidation

      lines
      |> LineValidation.validate_lines!(document_total)
      |> LineValidation.validate_unique_refs!()
  """

  require Logger

  alias Backfill.Connectors.Shared.{Currency, LineNormalization}

  @valid_line_types LineNormalization.valid_line_types()
  @rounding_tolerance Decimal.new("0.02")

  @doc """
  Validates canonical line invariants.

  Logs warnings for any violations but returns lines unchanged.
  Use this at the end of transformer pipelines.

  ## Examples

      lines = validate_lines!(lines, Decimal.new("118.00"))
  """
  def validate_lines!(lines, document_total \\ nil) when is_list(lines) do
    Enum.each(lines, &validate_line!/1)

    if document_total do
      validate_totals!(lines, document_total)
    end

    lines
  end

  @doc """
  Validates a single line for required fields and invariants.

  Logs warnings for violations.
  """
  def validate_line!(%{"line_type" => type, "amount" => amount} = line) do
    # Validate line_type
    unless type in @valid_line_types do
      Logger.warning("[LineValidation] Invalid line_type: #{type} (line_ref=#{line["line_ref"]})")
    end

    # Validate amount is non-negative Decimal
    validate_amount!(amount, line)

    # Validate required metadata by type
    validate_required_metadata!(line)

    line
  end

  def validate_line!(line) do
    Logger.warning(
      "[LineValidation] Line missing required fields (line_type, amount): #{inspect(line, limit: 200)}"
    )

    line
  end

  defp validate_amount!(amount, line) when is_struct(amount, Decimal) do
    if Decimal.lt?(amount, Decimal.new(0)) do
      Logger.warning(
        "[LineValidation] Line amount is negative: #{Decimal.to_string(amount)} (line_ref=#{line["line_ref"]})"
      )
    end
  end

  defp validate_amount!(amount, line) do
    Logger.warning(
      "[LineValidation] Line amount is not a Decimal: #{inspect(amount)} (line_ref=#{line["line_ref"]})"
    )
  end

  @doc """
  Validates required metadata by line type.

  Tax lines require `tax_behavior` in metadata.
  """
  def validate_required_metadata!(%{"line_type" => "tax", "metadata" => meta} = line)
      when is_map(meta) do
    unless Map.has_key?(meta, "tax_behavior") do
      Logger.warning(
        "[LineValidation] Tax line missing required metadata: tax_behavior (line_ref=#{line["line_ref"]})"
      )
    end

    line
  end

  def validate_required_metadata!(%{"line_type" => "tax"} = line) do
    Logger.warning("[LineValidation] Tax line missing metadata (line_ref=#{line["line_ref"]})")

    line
  end

  def validate_required_metadata!(line), do: line

  @doc """
  Validates that all line_refs are unique within the document.

  Logs a warning if duplicates are found.
  """
  def validate_unique_refs!(lines) when is_list(lines) do
    refs =
      lines
      |> Enum.map(& &1["line_ref"])
      |> Enum.reject(&is_nil/1)

    unique_refs = Enum.uniq(refs)

    if length(refs) != length(unique_refs) do
      duplicates = refs -- unique_refs
      Logger.warning("[LineValidation] Duplicate line_refs detected: #{inspect(duplicates)}")
    end

    lines
  end

  @doc """
  Validates that line totals reconcile with document total.

  Uses a rounding tolerance of $0.02 to account for floating-point precision.

  Formula: Total = Product/Service Revenue + Shipping + Tax - Discounts.
  Provider fees and handling charges should be represented as `service` lines
  with source metadata until they are promoted as first-class canonical types.
  """
  def validate_totals!(lines, expected_total) when is_list(lines) do
    revenue = sum_revenue_lines(lines)
    tax = sum_by_type(lines, "tax")
    discount = sum_by_type(lines, "discount")
    shipping = sum_by_type(lines, "shipping")

    computed =
      revenue
      |> Decimal.add(tax)
      |> Decimal.add(shipping)
      |> Decimal.sub(discount)

    expected = Currency.to_decimal(expected_total) || Decimal.new(0)
    diff = Decimal.abs(Decimal.sub(computed, expected))

    if Decimal.gt?(diff, @rounding_tolerance) do
      Logger.warning(
        "[LineValidation] Line total mismatch: computed=#{Decimal.to_string(computed)} expected=#{Decimal.to_string(expected)} diff=#{Decimal.to_string(diff)} " <>
          "(revenue=#{Decimal.to_string(revenue)}, tax=#{Decimal.to_string(tax)}, discount=#{Decimal.to_string(discount)}, " <>
          "shipping=#{Decimal.to_string(shipping)})"
      )
    end

    :ok
  end

  @doc """
  Computes the total from lines using the standard formula.

  Total = Product/Service Revenue + Shipping + Tax - Discounts.
  """
  def compute_total_from_lines(lines) when is_list(lines) do
    revenue = sum_revenue_lines(lines)
    tax = sum_by_type(lines, "tax")
    discount = sum_by_type(lines, "discount")
    shipping = sum_by_type(lines, "shipping")

    revenue
    |> Decimal.add(tax)
    |> Decimal.add(shipping)
    |> Decimal.sub(discount)
  end

  defp sum_revenue_lines(lines) do
    ["line_item", "product", "service"]
    |> Enum.map(&sum_by_type(lines, &1))
    |> Enum.reduce(Decimal.new(0), &Decimal.add/2)
  end

  defp sum_by_type(lines, type) do
    lines
    |> Enum.filter(&(&1["line_type"] == type))
    |> Enum.map(& &1["amount"])
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce(Decimal.new(0), &Decimal.add/2)
  end
end
