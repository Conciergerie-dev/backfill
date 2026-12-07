# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.CanonicalJSON do
  @moduledoc """
  Canonical JSON encoding for content-addressed LedgerCI artifacts.

  Canonicalization is deliberately shared by semantic hashes, execution
  manifests, extension digests, and evidence. Map keys are converted to strings
  and sorted recursively, decimals are rendered without insignificant zeros,
  atoms are rendered as strings, and temporal values use ISO 8601.

  List order is preserved. A caller whose list is semantically unordered must
  sort it before hashing; `Backfill.LedgerCI.SemanticHash` does that for journal
  entries and their lines.
  """

  @type canonical_value ::
          nil
          | boolean()
          | number()
          | String.t()
          | [canonical_value()]
          | Jason.OrderedObject.t()

  @doc "Returns a recursively normalized value suitable for canonical JSON encoding."
  @spec normalize(term()) :: canonical_value()
  def normalize(%Decimal{} = value) do
    if Decimal.equal?(value, Decimal.new(0)) do
      "0"
    else
      value
      |> Decimal.normalize()
      |> Decimal.to_string(:normal)
    end
  end

  def normalize(%Date{} = value), do: Date.to_iso8601(value)

  def normalize(%DateTime{} = value) do
    value
    |> DateTime.to_unix(:microsecond)
    |> DateTime.from_unix!(:microsecond)
    |> DateTime.to_iso8601()
  end

  def normalize(%NaiveDateTime{} = value) do
    value
    |> Map.put(:microsecond, {elem(value.microsecond, 0), 6})
    |> NaiveDateTime.to_iso8601()
  end

  def normalize(%Ash.NotLoaded{} = value) do
    raise ArgumentError,
          "cannot encode unloaded Ash field #{inspect(value.field)} as canonical JSON; load or omit it"
  end

  def normalize(%Ecto.Association.NotLoaded{} = value) do
    raise ArgumentError,
          "cannot encode unloaded Ecto association #{inspect(value.__field__)} as canonical JSON; load or omit it"
  end

  def normalize(%_{} = value) do
    value
    |> Map.from_struct()
    |> normalize()
  end

  def normalize(value) when is_map(value) do
    value
    |> Enum.map(fn {key, nested_value} ->
      {normalize_key!(key), normalize(nested_value)}
    end)
    |> reject_duplicate_keys!()
    |> Enum.sort_by(fn {key, _nested_value} -> key end)
    |> Jason.OrderedObject.new()
  end

  def normalize(value) when is_list(value), do: Enum.map(value, &normalize/1)

  def normalize(value) when is_atom(value) and value not in [nil, true, false] do
    Atom.to_string(value)
  end

  def normalize(value)
      when is_nil(value) or is_boolean(value) or is_binary(value) or is_integer(value) or
             is_float(value),
      do: value

  def normalize(value) do
    raise ArgumentError, "cannot encode #{inspect(value)} as canonical JSON"
  end

  @doc "Encodes a value as canonical JSON."
  @spec encode!(term(), keyword()) :: String.t()
  def encode!(value, opts \\ []) do
    value
    |> normalize()
    |> Jason.encode!(opts)
  end

  @doc "Returns the lowercase hexadecimal SHA-256 digest of canonical JSON."
  @spec sha256(term()) :: String.t()
  def sha256(value) do
    value
    |> encode!()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  defp normalize_key!(key) when is_binary(key), do: key
  defp normalize_key!(key) when is_atom(key), do: Atom.to_string(key)

  defp normalize_key!(key) do
    raise ArgumentError,
          "canonical JSON object keys must be strings or atoms, got: #{inspect(key)}"
  end

  defp reject_duplicate_keys!(pairs) do
    Enum.reduce(pairs, {MapSet.new(), []}, fn {key, value}, {seen, acc} ->
      if MapSet.member?(seen, key) do
        raise ArgumentError,
              "canonical JSON object contains duplicate key after normalization: #{inspect(key)}"
      end

      {MapSet.put(seen, key), [{key, value} | acc]}
    end)
    |> elem(1)
  end
end
