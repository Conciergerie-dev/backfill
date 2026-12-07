# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.FcAccountLinkWorker do
  @moduledoc "Finishes linking FC accounts once Stripe supplies their currency."
  use Oban.Worker,
    queue: :bank_sync,
    max_attempts: 10,
    unique: [
      period: :infinity,
      keys: [:tenant_id, :fc_account_id],
      states: [:available, :scheduled, :executing, :retryable]
    ]

  alias Backfill.Stripe.Config

  alias Backfill.Stripe.FinancialConnections.{
    Client,
    EventHandler,
    Ownership,
    TransactionTransformer
  }

  alias Backfill.Workers.Helpers

  def enqueue(account_id, tenant_id) do
    case %{fc_account_id: account_id, tenant_id: tenant_id} |> new() |> Oban.insert() do
      {:ok, job} -> {:ok, %{status: :pending, fc_account_id: account_id, job_id: job.id}}
      {:error, reason} -> {:error, :transient, reason}
    end
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"tenant_id" => tenant_id, "fc_account_id" => account_id}}) do
    with {:ok, tenant} <- Helpers.get_tenant(tenant_id),
         {:ok, account} <- Ownership.fetch_account(account_id, tenant_id, Config.api_key()) do
      case TransactionTransformer.account_currency(account) do
        {:ok, _currency} ->
          complete_link(account, tenant)

        {:error, :currency_unavailable} ->
          await_currency(account_id, account)

        {:error, reason} ->
          {:cancel, reason}
      end
    else
      {:error, :account_ownership_mismatch} -> {:cancel, :account_ownership_mismatch}
      error -> error
    end
  end

  defp await_currency(account_id, account) do
    case get_in(account, ["balance_refresh", "status"]) do
      nil ->
        with {:ok, _} <- Client.refresh_account(account_id, ["balance"], Config.api_key()) do
          {:error, :awaiting_account_currency}
        end

      _ ->
        {:error, :awaiting_account_currency}
    end
  end

  defp complete_link(account, tenant) do
    event = %{"type" => "financial_connections.account.created", "data" => %{"object" => account}}

    case EventHandler.handle_event(event, tenant: tenant) do
      {:ok, %{bank_account_id: id}} ->
        Phoenix.PubSub.broadcast(
          Backfill.PubSub,
          "tenant:#{tenant.id}:bank_accounts",
          {:bank_account_updated, id}
        )

        :ok

      {:error, :transient, reason} ->
        {:error, reason}

      {:error, :permanent, reason} ->
        {:cancel, reason}

      error ->
        error
    end
  end
end
