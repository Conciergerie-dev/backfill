# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Check do
  @moduledoc false

  @spec result(String.t(), boolean(), keyword()) :: map()
  def result(id, passed?, opts \\ []) do
    %{
      "id" => id,
      "status" => if(passed?, do: "passed", else: "failed"),
      "severity" => Keyword.get(opts, :severity, "error"),
      "message" =>
        Keyword.get(opts, :message, if(passed?, do: "check passed", else: "check failed")),
      "expected" => normalize(Keyword.get(opts, :expected)),
      "actual" => normalize(Keyword.get(opts, :actual)),
      "record_ids" => Keyword.get(opts, :record_ids, [])
    }
  end

  @spec error(String.t(), Exception.t() | term()) :: map()
  def error(id, reason) do
    %{
      "id" => id,
      "status" => "error",
      "severity" => "error",
      "message" => Exception.format(:error, reason, []),
      "expected" => nil,
      "actual" => nil,
      "record_ids" => []
    }
  end

  defp normalize(nil), do: nil
  defp normalize(value) when is_boolean(value), do: value
  defp normalize(%Decimal{} = value), do: Decimal.to_string(value)
  defp normalize(%Date{} = value), do: Date.to_iso8601(value)
  defp normalize(%DateTime{} = value), do: DateTime.to_iso8601(value)
  defp normalize(value) when is_atom(value), do: Atom.to_string(value)
  defp normalize(value) when is_list(value), do: Enum.map(value, &normalize/1)

  defp normalize(value) when is_map(value) do
    Map.new(value, fn {key, nested} -> {to_string(key), normalize(nested)} end)
  end

  defp normalize(value), do: value
end
