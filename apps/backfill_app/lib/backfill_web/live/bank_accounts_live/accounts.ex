# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.BankAccountsLive.Accounts do
  @moduledoc """
  Event handlers for bank account management in Bank Accounts.

  Handles Stripe Financial Connections linking, transaction syncing,
  and manual account/transaction modal triggers.

  All public functions accept `(params, socket)` and return
  `{:noreply, socket}` — intended to be called from
  `BankAccountsLive.handle_event/3` delegation clauses.
  """
  import Phoenix.LiveView, only: [put_flash: 3, push_event: 3]
  import Phoenix.Component, only: [assign: 3]

  alias Backfill.Workers.FcSyncWorker
  alias BackfillWeb.BankAccountsLive.AddTransactionModal
  alias BackfillWeb.BankAccountsLive.Data

  require Logger

  def handle_start_linking(_params, socket) do
    tenant = socket.assigns.tenant

    if is_nil(tenant) do
      {:noreply, put_flash(socket, :error, "Please log in to link bank accounts")}
    else
      {:noreply,
       socket
       |> assign(:linking, true)
       |> push_event("fc:start_linking", %{
         tenant_id: tenant.id,
         api_origin: BackfillWeb.BrowserApi.base_url(),
         browser_api_token: socket.assigns[:browser_api_token]
       })}
    end
  end

  def handle_fc_session_created(_params, socket) do
    {:noreply, socket}
  end

  def handle_fc_accounts_linked(%{"accounts" => accounts} = params, socket) do
    pending = params["accounts_pending"] || 0

    message =
      if pending > 0,
        do:
          "Bank connection received. #{pending} account(s) are waiting for bank details from Stripe and will appear automatically.",
        else: "Successfully linked #{length(accounts)} account(s)"

    Logger.info("FC accounts linked", accounts: inspect(accounts))

    socket =
      socket
      |> assign(:linking, false)
      |> put_flash(:success, message)
      |> Data.load_bank_accounts()

    # Refresh selected_account from the reloaded list so the toolbar
    # switches from Re-link to Sync after a successful reconnect.
    socket =
      if selected = socket.assigns[:selected_account] do
        refreshed =
          Enum.find(socket.assigns.bank_accounts, fn a -> a.id == selected.id end)

        assign(socket, :selected_account, refreshed || selected)
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_fc_linking_cancelled(_params, socket) do
    {:noreply,
     socket
     |> assign(:linking, false)}
  end

  def handle_fc_linking_error(%{"error" => error}, socket) do
    Logger.error("FC linking error", error: error)

    {:noreply,
     socket
     |> assign(:linking, false)
     |> put_flash(:error, "Failed to link accounts: #{error}")}
  end

  def handle_sync_transactions(%{"account_id" => account_id}, socket) do
    tenant = socket.assigns.tenant

    case FcSyncWorker.new_account_sync(%{
           bank_account_id: account_id,
           tenant_id: tenant.id,
           trigger_source: "manual"
         })
         |> Oban.insert() do
      {:ok, _job} ->
        {:noreply,
         socket
         |> assign(:syncing_account_id, account_id)
         |> put_flash(:success, "Transaction sync started")}

      {:error, reason} ->
        Logger.error("Failed to start sync", reason: inspect(reason))
        {:noreply, put_flash(socket, :error, "Failed to start sync")}
    end
  end

  def handle_sync_all_accounts(_params, socket) do
    tenant = socket.assigns.tenant
    bank_accounts = socket.assigns.bank_accounts

    if Enum.empty?(bank_accounts) do
      {:noreply, put_flash(socket, :error, "No bank accounts to sync")}
    else
      results =
        Enum.map(bank_accounts, fn account ->
          FcSyncWorker.new_account_sync(%{
            bank_account_id: account.id,
            tenant_id: tenant.id,
            trigger_source: "manual"
          })
          |> Oban.insert()
        end)

      success_count = Enum.count(results, &match?({:ok, _}, &1))

      if success_count > 0 do
        first_account = List.first(bank_accounts)

        {:noreply,
         socket
         |> assign(:syncing_account_id, first_account.id)
         |> put_flash(:info, "Syncing #{success_count} account(s)...")}
      else
        {:noreply, put_flash(socket, :error, "Failed to start sync")}
      end
    end
  end

  def handle_open_add_transaction(_params, socket) do
    send_update(AddTransactionModal,
      id: "add-transaction-modal",
      action: :open,
      tenant: socket.assigns.tenant,
      account: socket.assigns.selected_account,
      actor: socket.assigns[:actor]
    )

    {:noreply, socket}
  end

  defp send_update(module, opts) do
    Phoenix.LiveView.send_update(module, opts)
  end
end
