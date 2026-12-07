# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Errors.UserMessage do
  @moduledoc """
  Formats low-level error text into user-facing messages.
  """

  @generic_error_message "An unexpected error occurred. Please retry or contact support if the issue persists."

  @technical_patterns [
    "[Elixir.",
    "DBConnection",
    "Postgrex",
    "GenServer",
    "connection not available",
    "connection pool",
    "** (",
    "#PID<",
    "Splode.Stacktrace",
    "Ecto.Adapters",
    "start_link/",
    "CaseClauseError",
    "no case clause matching",
    "FunctionClauseError",
    "no function clause matching",
    "ArgumentError",
    "queue_target",
    "pool_size",
    "%{"
  ]

  @doc """
  Returns a user-safe message, replacing technical diagnostics with a generic fallback.
  """
  def sanitize(message, opts \\ [])

  def sanitize(message, opts) when is_binary(message) do
    fallback = Keyword.get(opts, :fallback, @generic_error_message)

    if Enum.any?(@technical_patterns, &String.contains?(message, &1)) do
      fallback
    else
      message
    end
  end

  def sanitize(_message, opts) do
    Keyword.get(opts, :fallback, @generic_error_message)
  end

  @doc """
  Caps a string at `max_length` characters, using an ellipsis when truncation is needed.
  """
  def truncate(message, max_length) when is_binary(message) and is_integer(max_length) do
    cond do
      max_length <= 0 ->
        ""

      String.length(message) <= max_length ->
        message

      max_length == 1 ->
        "…"

      true ->
        String.slice(message, 0, max_length - 1) <> "…"
    end
  end
end
