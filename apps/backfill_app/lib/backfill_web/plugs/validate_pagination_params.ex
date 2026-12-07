# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.ValidatePaginationParams do
  @moduledoc """
  Rejects malformed common pagination query parameters before they reach API controllers.

  Controllers still own endpoint-specific maximums, but `limit` and `page` must be
  integer values greater than or equal to 1 whenever present, and `limit` is capped
  at 1000 to bound query cost (a missing/over-large cap is an easy way to trigger
  expensive full-table scans).
  """

  import Plug.Conn

  alias BackfillWeb.Api.ResponseHelpers

  # Hard ceiling on rows per page across the authenticated API. Endpoints may
  # enforce a lower maximum; this is the backstop that prevents an unbounded
  # `limit` from materializing an arbitrarily large result set.
  @max_limit 1000

  def init(opts), do: opts

  def call(conn, _opts) do
    conn = fetch_query_params(conn)

    errors =
      %{}
      |> validate_optional_positive_integer(conn.query_params, "limit", max: @max_limit)
      |> validate_optional_positive_integer(conn.query_params, "page")

    if map_size(errors) == 0 do
      conn
    else
      conn
      |> ResponseHelpers.validation_error("Invalid pagination params",
        errors: field_errors(errors),
        details: errors
      )
      |> halt()
    end
  end

  defp validate_optional_positive_integer(errors, params, key, opts \\ []) do
    case Map.fetch(params, key) do
      :error ->
        errors

      {:ok, value} ->
        case positive_integer(value, Keyword.get(opts, :max)) do
          :ok -> errors
          {:error, message} -> Map.put(errors, key, message)
        end
    end
  end

  defp positive_integer(value, max) when is_binary(value) do
    case Integer.parse(value) do
      {int, ""} -> positive_integer(int, max)
      _ -> {:error, "must be an integer"}
    end
  end

  defp positive_integer(value, _max) when is_integer(value) and value < 1 do
    {:error, "must be greater than or equal to 1"}
  end

  defp positive_integer(value, max) when is_integer(value) and is_integer(max) and value > max do
    {:error, "must be less than or equal to #{max}"}
  end

  defp positive_integer(value, _max) when is_integer(value), do: :ok

  defp positive_integer(_value, _max), do: {:error, "must be an integer"}

  defp field_errors(errors) do
    Enum.map(errors, fn {field, message} ->
      %{field: field, code: "invalid", message: message}
    end)
  end
end
