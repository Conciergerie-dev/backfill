# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.ListFilters do
  @moduledoc """
  Shared validation and query application for API list filters.

  Query builders use these helpers so invalid enum/date filters return a
  standard validation error instead of silently widening list results.
  """

  alias Backfill.Contracts.ItemTypeNormalizer

  def apply_enum(query, _field, value, _allowed_values, _param_name) when value in [nil, ""] do
    {:ok, query}
  end

  def apply_enum(query, field, value, allowed_values, param_name) when is_binary(value) do
    case Map.fetch(allowed_values, value) do
      {:ok, parsed} ->
        {:ok, Ash.Query.do_filter(query, [{field, [eq: parsed]}])}

      :error ->
        invalid_enum(value, allowed_values, param_name)
    end
  end

  def apply_enum(_query, _field, value, allowed_values, param_name) do
    invalid_enum(value, allowed_values, param_name)
  end

  def apply_enum_choice(query, value, _field_values, _param_name) when value in [nil, ""] do
    {:ok, query}
  end

  def apply_enum_choice(query, value, field_values, param_name) when is_binary(value) do
    match =
      Enum.find_value(field_values, fn {field, allowed_values} ->
        case Map.fetch(allowed_values, value) do
          {:ok, parsed} -> {field, parsed}
          :error -> nil
        end
      end)

    case match do
      {field, parsed} ->
        {:ok, Ash.Query.do_filter(query, [{field, [eq: parsed]}])}

      nil ->
        allowed_values =
          field_values
          |> Enum.flat_map(fn {_field, values} -> Map.keys(values) end)
          |> Enum.uniq()
          |> Enum.sort()

        {:error, {:invalid_payload, %{param_name => enum_message(value, allowed_values)}}}
    end
  end

  def apply_enum_choice(_query, value, field_values, param_name) do
    allowed_values =
      field_values
      |> Enum.flat_map(fn {_field, values} -> Map.keys(values) end)
      |> Enum.uniq()
      |> Enum.sort()

    {:error, {:invalid_payload, %{param_name => enum_message(value, allowed_values)}}}
  end

  def apply_date_range(query, field, start_date, end_date, kind \\ :date) do
    with {:ok, start_value} <- parse_boundary("start_date", start_date, :start, kind),
         {:ok, end_value} <- parse_boundary("end_date", end_date, :end, kind) do
      query =
        query
        |> maybe_apply_boundary(field, :gte, start_value)
        |> maybe_apply_boundary(field, :lte, end_value)

      {:ok, query}
    end
  end

  def validate_item_type(value, param_name \\ "type")

  def validate_item_type(value, _param_name) when value in [nil, ""], do: {:ok, nil}

  def validate_item_type(value, param_name) when is_binary(value) do
    case ItemTypeNormalizer.resource_atom(value) do
      nil ->
        {:error, {:invalid_payload, %{param_name => "must be one of good, service"}}}

      item_type ->
        {:ok, item_type}
    end
  end

  def validate_item_type(_value, param_name) do
    {:error, {:invalid_payload, %{param_name => "must be one of good, service"}}}
  end

  defp invalid_enum(value, allowed_values, param_name) do
    allowed = allowed_values |> Map.keys() |> Enum.sort()
    {:error, {:invalid_payload, %{param_name => enum_message(value, allowed)}}}
  end

  defp enum_message(value, allowed_values) when is_binary(value) do
    "invalid value #{inspect(value)}; must be one of #{Enum.join(allowed_values, ", ")}"
  end

  defp enum_message(_value, allowed_values) do
    "must be one of #{Enum.join(allowed_values, ", ")}"
  end

  defp parse_boundary(_param_name, value, _side, _kind) when value in [nil, ""], do: {:ok, nil}

  defp parse_boundary(param_name, value, side, kind) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> {:ok, boundary_value(date, side, kind)}
      {:error, _} -> invalid_date(param_name)
    end
  end

  defp parse_boundary(param_name, _value, _side, _kind), do: invalid_date(param_name)

  defp invalid_date(param_name) do
    {:error, {:invalid_payload, %{param_name => "invalid date format, expected YYYY-MM-DD"}}}
  end

  defp boundary_value(date, _side, :date), do: date
  defp boundary_value(date, :start, :datetime), do: DateTime.new!(date, ~T[00:00:00], "Etc/UTC")
  defp boundary_value(date, :end, :datetime), do: DateTime.new!(date, ~T[23:59:59], "Etc/UTC")

  defp maybe_apply_boundary(query, _field, _op, nil), do: query

  defp maybe_apply_boundary(query, field, op, value) do
    Ash.Query.do_filter(query, [{field, [{op, value}]}])
  end
end
