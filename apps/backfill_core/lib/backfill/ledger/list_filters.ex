# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.ListFilters do
  @moduledoc """
  Shared read-filter validation for ledger list endpoints (journal entries and
  chart-of-accounts), used by both the REST API and the MCP list tools so
  invalid status / account_type values are rejected identically instead of
  silently widening the result set.
  """
  require Ash.Query
  import Ash.Expr

  alias Backfill.Resources.Finance.Account

  # Ordered list drives both the documented schema enum and the error message.
  @journal_entry_status_names ~w(draft posted pending_reversal reversed superseded deleted)
  @journal_entry_statuses %{
    "draft" => :draft,
    "posted" => :posted,
    "pending_reversal" => :pending_reversal,
    "reversed" => :reversed,
    "superseded" => :superseded,
    "deleted" => :deleted
  }

  def journal_entry_statuses, do: @journal_entry_status_names
  def account_types, do: Account.valid_account_types()

  def journal_entry_status(query, status) when status in [nil, ""],
    do: {:ok, Ash.Query.filter(query, expr(status != :deleted))}

  def journal_entry_status(query, status) when is_binary(status) do
    case Map.fetch(@journal_entry_statuses, status) do
      {:ok, value} ->
        {:ok, Ash.Query.filter(query, expr(status == ^value))}

      :error ->
        {:error,
         "Invalid status: #{status}. Expected one of: #{Enum.join(@journal_entry_status_names, ", ")}."}
    end
  end

  # Validates the account_type string against the allowlist. Returns {:ok, type|nil}
  # or {:error, message}. Application differs by surface (in-memory vs query), so
  # this only validates.
  def validate_account_type(nil), do: {:ok, nil}
  def validate_account_type(""), do: {:ok, nil}

  def validate_account_type(type) when is_binary(type) do
    if type in account_types() do
      {:ok, type}
    else
      {:error,
       "Invalid account_type: #{type}. Expected one of: #{Enum.join(account_types(), ", ")}."}
    end
  end

  # Defensive fallback for non-string JSON values (numbers, arrays, etc.) so a
  # malformed filter returns a validation error instead of a FunctionClauseError.
  def validate_account_type(_type) do
    {:error, "Invalid account_type. Expected one of: #{Enum.join(account_types(), ", ")}."}
  end
end
