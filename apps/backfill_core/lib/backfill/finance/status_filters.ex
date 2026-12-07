# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.StatusFilters do
  @moduledoc """
  Shared status-filter parsing + application for the invoice and expense list
  endpoints. Used by both the REST API query builders and the MCP list tools so
  documented status aliases map onto the same underlying approval_status /
  payment_status fields and unknown values are rejected identically on both
  surfaces. Each function returns `{:ok, query}` or `{:error, message}`.
  """
  require Ash.Query
  import Ash.Expr

  @invoice_approval_statuses %{
    "draft" => :draft,
    "pending_approval" => :pending_approval,
    "approved" => :approved,
    "rejected" => :rejected,
    "void" => :void
  }
  @invoice_payment_statuses %{
    "open" => :unpaid,
    "unpaid" => :unpaid,
    "paid" => :paid,
    "partially_paid" => :partially_paid,
    "uncollectible" => :uncollectible
  }
  @invoice_statuses ~w(draft pending_approval approved rejected void open unpaid paid partially_paid uncollectible)

  @expense_statuses %{
    "draft" => :draft,
    "pending" => :pending_approval,
    "pending_approval" => :pending_approval,
    "approved" => :approved,
    "rejected" => :rejected,
    "void" => :void
  }

  def invoice_statuses, do: @invoice_statuses
  def expense_statuses, do: Map.keys(@expense_statuses)

  def invoice(query, status) when status in [nil, ""], do: {:ok, query}

  def invoice(query, status) when is_binary(status) do
    cond do
      status == "open" ->
        {:ok,
         Ash.Query.filter(query, expr(approval_status == :approved and payment_status == :unpaid))}

      Map.has_key?(@invoice_approval_statuses, status) ->
        value = Map.fetch!(@invoice_approval_statuses, status)
        {:ok, Ash.Query.filter(query, expr(approval_status == ^value))}

      Map.has_key?(@invoice_payment_statuses, status) ->
        value = Map.fetch!(@invoice_payment_statuses, status)
        {:ok, Ash.Query.filter(query, expr(payment_status == ^value))}

      true ->
        {:error,
         "Invalid invoice status: #{status}. Expected one of: #{Enum.join(@invoice_statuses, ", ")}."}
    end
  end

  def expense(query, status) when status in [nil, ""], do: {:ok, query}

  def expense(query, status) when is_binary(status) do
    case Map.fetch(@expense_statuses, status) do
      {:ok, value} ->
        {:ok, Ash.Query.filter(query, expr(approval_status == ^value))}

      :error ->
        {:error,
         "Invalid expense status: #{status}. Expected one of: #{Enum.join(Map.keys(@expense_statuses), ", ")}."}
    end
  end
end
