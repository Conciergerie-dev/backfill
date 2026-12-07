# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.InvoiceLineIdentity do
  @moduledoc """
  Invoice-specific stable line identity shared by its codec and adapter.

  Provider line references may replace generated UI ordinals, while list
  position, display order, and blank identifiers never become authority.
  """

  @ui_line_key_pattern ~r/^line_\d+$/

  @doc "Returns the stable key selected from a canonical line key and provider reference."
  @spec stable_key(term(), term()) :: String.t() | nil
  def stable_key(line_key, line_ref) do
    line_key = normalize_key(line_key)
    line_ref = normalize_key(line_ref)

    cond do
      line_ref && unstable_ui_key?(line_key) -> line_ref
      line_key -> line_key
      line_ref -> line_ref
      true -> nil
    end
  end

  @doc "Trims a candidate line key and rejects blank or non-string values."
  @spec normalize_key(term()) :: String.t() | nil
  def normalize_key(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      normalized -> normalized
    end
  end

  def normalize_key(_value), do: nil

  @doc "Returns whether a key is a generated UI ordinal rather than stable identity."
  @spec unstable_ui_key?(term()) :: boolean()
  def unstable_ui_key?(key) when is_binary(key),
    do: Regex.match?(@ui_line_key_pattern, key)

  def unstable_ui_key?(_key), do: false
end
