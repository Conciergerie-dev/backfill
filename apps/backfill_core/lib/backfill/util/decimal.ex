# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Util.Decimal do
  @moduledoc """
  Small Decimal normalization helpers used across the umbrella.

  This intentionally lives in `backfill_core` so both `backfill_core` and
  `backfill_app` can share consistent casting behavior.
  """

  @type t :: Decimal.t()

  @doc """
  Casts common numeric representations to `Decimal`.

  Returns `nil` when the input is `nil` or cannot be safely converted.
  """
  @spec cast(term()) :: t() | nil
  def cast(nil), do: nil
  def cast(%Decimal{} = d), do: d
  def cast(i) when is_integer(i), do: Decimal.new(i)
  def cast(f) when is_float(f), do: Decimal.from_float(f)

  def cast(s) when is_binary(s) do
    case Decimal.parse(s) do
      {d, _rest} -> d
      :error -> nil
    end
  end

  def cast(other) do
    Decimal.new(other)
  rescue
    _ -> nil
  end

  @doc """
  Like `cast/1`, but returns a default value when `cast/1` returns `nil`.
  """
  @spec cast(term(), default: t()) :: t()
  def cast(value, default: %Decimal{} = default) do
    cast(value) || default
  end
end
