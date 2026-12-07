# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Stripe.FinancialConnections.Ownership do
  @moduledoc """
  Verifies FC account ownership against the customer created by the platform.

  Both the account holder and customer metadata come from server-side Stripe
  reads. Account IDs supplied by callers are never tenant authorization.
  """

  alias Backfill.Stripe.FinancialConnections.Client

  @doc "Fetches and authorizes the complete batch before callers apply any side effects."
  def fetch_accounts(account_ids, tenant_id, api_key) when is_list(account_ids) do
    Enum.reduce_while(Enum.uniq(account_ids), {:ok, []}, fn account_id, {:ok, accounts} ->
      case fetch_account(account_id, tenant_id, api_key) do
        {:ok, account} -> {:cont, {:ok, [account | accounts]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, accounts} -> {:ok, Enum.reverse(accounts)}
      error -> error
    end
  end

  @doc "Refetches ownership so deferred linking cannot rely on stale authorization."
  def fetch_account(account_id, tenant_id, api_key) do
    with true <- is_binary(account_id) and Regex.match?(~r/^fca_[A-Za-z0-9_]+$/, account_id),
         {:ok, %{"id" => ^account_id} = account} <- Client.get_account(account_id, api_key),
         %{"type" => "customer", "customer" => customer_id} <- account["account_holder"],
         true <- is_binary(customer_id) and Regex.match?(~r/^cus_[A-Za-z0-9_]+$/, customer_id),
         {:ok, %{"id" => ^customer_id, "metadata" => metadata}} <-
           Client.get_customer(customer_id, api_key),
         %{"tenant_id" => ^tenant_id, "purpose" => "platform_financial_connections"} <- metadata do
      {:ok, account}
    else
      {:error, :not_found} -> {:error, :account_ownership_mismatch}
      {:error, reason} -> {:error, reason}
      _invalid -> {:error, :account_ownership_mismatch}
    end
  end
end
