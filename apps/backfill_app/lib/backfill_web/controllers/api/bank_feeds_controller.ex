# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.BankFeedsController do
  # harness:ignore BF001 BF002 — FC account linking uses authorize?: false because
  # account adoption/creation runs as a trusted platform path (already gated by
  # UserAuth + UploadAuth admin session and a banking:write check). The actor IS
  # available on the conn, so we still pass it through for audit attribution.
  @moduledoc """
  API controller for bank feeds operations.

  Provides endpoints for:
  - Creating Stripe Financial Connections sessions for account linking
  - Handling FC account linked callbacks
  """
  use BackfillWeb, :controller

  alias Backfill.Banking.ProviderEligibility
  alias Backfill.Domains.Banking
  alias Backfill.Finance.BankAccountService
  alias Backfill.Permissions
  alias Backfill.Stripe.Config, as: StripeConfig
  alias Backfill.Stripe.FinancialConnections.Client, as: StripeClient
  alias Backfill.Stripe.FinancialConnections.Ownership
  alias Backfill.Stripe.FinancialConnections.TransactionTransformer
  alias Backfill.Workers.FcAccountLinkWorker

  require Logger

  @doc """
  Creates a Stripe Financial Connections session for account linking.

  Uses Backfill's platform Stripe credentials.

  Returns:
  - `client_secret` - The FC session client secret for Stripe.js
  - `session_id` - The FC session ID
  - `publishable_key` - The Stripe publishable key for Stripe.js
  """
  def create_fc_session(conn, params) do
    with {:ok, tenant, tenant_id} <- authenticated_tenant(conn, params),
         :ok <- require_banking_write(conn),
         {:ok, api_key, publishable_key} <- bank_link_config(),
         {:ok, fc_session} <- create_platform_session(api_key, tenant_id, tenant) do
      Logger.info("Platform FC session created",
        session_id: fc_session["id"],
        tenant_id: tenant_id
      )

      json(conn, %{
        client_secret: fc_session["client_secret"],
        session_id: fc_session["id"],
        publishable_key: publishable_key
      })
    else
      {:error, :bank_link_not_configured} ->
        conn
        |> put_status(:service_unavailable)
        |> json(%{error: "Bank linking is not configured. Please contact support."})

      {:error, :bank_country_unsupported} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: "Bank linking is not enabled for this tenant country and capability."})

      {:error, status, message} ->
        conn
        |> put_status(status)
        |> json(%{error: message})

      {:error, reason} ->
        Logger.error("Failed to create platform FC session", reason: inspect(reason))

        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: "Failed to create session"})
    end
  end

  @doc """
  Handles the callback after accounts are linked via Stripe.js.

  Creates BankAccount records for each linked account.
  """
  def fc_accounts_linked(conn, %{"accounts" => account_ids} = params) when is_list(account_ids) do
    with {:ok, _tenant, tenant_id} <- authenticated_tenant(conn, params),
         :ok <- require_banking_write(conn),
         api_key <- StripeConfig.api_key(),
         false <- blank?(api_key),
         {:ok, accounts} <- Ownership.fetch_accounts(account_ids, tenant_id, api_key),
         {:ok, results, pending} <-
           create_platform_bank_accounts(api_key, accounts, tenant_id, conn.assigns[:actor]) do
      json(conn, %{
        success: true,
        accounts_created: length(results),
        accounts_pending: length(pending),
        accounts: Enum.map(results, &format_bank_account/1)
      })
    else
      true ->
        conn
        |> put_status(:service_unavailable)
        |> json(%{error: "Bank linking is not configured"})

      {:error, status, message} ->
        conn
        |> put_status(status)
        |> json(%{error: message})

      {:error, :account_ownership_mismatch} ->
        conn
        |> put_status(:forbidden)
        |> json(%{error: "Bank account ownership could not be verified"})

      {:error, _reason} ->
        conn
        |> put_status(:service_unavailable)
        |> json(%{error: "Bank account ownership verification is unavailable"})
    end
  end

  def fc_accounts_linked(conn, _params) do
    conn
    |> put_status(:bad_request)
    |> json(%{error: "Missing accounts"})
  end

  # Private functions

  defp bank_link_config do
    api_key = StripeConfig.api_key()

    publishable_key =
      Application.get_env(:backfill_core, :stripe_publishable_key) ||
        System.get_env("STRIPE_PUBLISHABLE_KEY")

    if blank?(api_key) or blank?(publishable_key) do
      {:error, :bank_link_not_configured}
    else
      {:ok, api_key, publishable_key}
    end
  end

  defp format_bank_account(bank_account) do
    %{
      id: bank_account.id,
      name: bank_account.name,
      institution_name: bank_account.institution_name,
      mask: bank_account.mask,
      account_type: bank_account.account_type,
      current_balance: bank_account.current_balance
    }
  end

  defp authenticated_tenant(conn, params) do
    case conn.assigns[:current_tenant] do
      %{id: tenant_id} = tenant ->
        case Map.get(params, "tenant_id") do
          nil -> {:ok, tenant, tenant_id}
          ^tenant_id -> {:ok, tenant, tenant_id}
          _mismatch -> {:error, :forbidden, "Tenant mismatch"}
        end

      _ ->
        {:error, :unauthorized, "Unauthorized"}
    end
  end

  defp require_banking_write(conn) do
    if Permissions.has_permission?(conn.assigns[:actor], "banking:write") do
      :ok
    else
      {:error, :forbidden, "This endpoint requires banking write access"}
    end
  end

  defp blank?(value), do: is_nil(value) or value == ""

  defp create_platform_session(api_key, tenant_id, tenant) do
    customer_metadata = %{
      tenant_id: tenant_id,
      tenant_name: tenant.name || "Unknown",
      purpose: "platform_financial_connections"
    }

    with {:ok, countries} <-
           ProviderEligibility.countries(:stripe_financial_connections, tenant),
         {:ok, %{"id" => customer_id}} <-
           StripeClient.create_customer(
             %{name: tenant.name || "Backfill User", metadata: customer_metadata},
             api_key
           ) do
      params = %{
        account_holder: %{type: "customer", customer: customer_id},
        permissions: ["balances", "ownership", "transactions"],
        prefetch: ["balances"],
        filters: %{countries: countries}
      }

      Logger.info("Creating platform FC session", params: inspect(params))

      case StripeClient.create_session(params, api_key) do
        {:ok, body} when is_map(body) -> {:ok, body}
        {:error, reason} -> {:error, reason}
      end
    else
      {:error, :bank_country_unsupported} = error ->
        error

      {:error, reason} ->
        Logger.error("Failed to create platform FC customer", error: inspect(reason))
        {:error, reason}
    end
  end

  defp create_platform_bank_accounts(api_key, accounts, tenant_id, actor)
       when is_list(accounts) do
    results =
      Enum.map(accounts, &link_platform_bank_account(api_key, &1, tenant_id, actor))

    successful = for {:ok, acc} <- results, do: acc
    pending = for {:pending, id} <- results, do: id
    {:ok, successful, pending}
  end

  defp link_platform_bank_account(api_key, fc_account, tenant_id, actor) do
    account_id = fc_account["id"]

    case upsert_platform_bank_account(fc_account, tenant_id, actor) do
      {:ok, %{status: :pending, fc_account_id: id}} ->
        {:pending, id}

      {:ok, bank_account} ->
        :ok = subscribe_platform_bank_account(api_key, account_id, bank_account.id)
        {:ok, bank_account}

      {:error, reason} ->
        Logger.error("Failed to create platform bank account",
          fc_account_id: account_id,
          reason: inspect(reason)
        )

        {:error, account_id, reason}
    end
  end

  defp subscribe_platform_bank_account(api_key, account_id, bank_account_id) do
    case StripeClient.subscribe_account(account_id, ["transactions"], api_key) do
      {:ok, _account} ->
        Logger.info("Subscribed FC account to transaction refreshes",
          fc_account_id: account_id,
          bank_account_id: bank_account_id
        )

        :ok

      {:error, reason} ->
        Logger.warning("Failed to subscribe FC account to transaction refreshes",
          fc_account_id: account_id,
          bank_account_id: bank_account_id,
          reason: inspect(reason)
        )

        :ok
    end
  end

  defp upsert_platform_bank_account(fc_account, tenant_id, actor) do
    institution_name =
      get_in(fc_account, ["institution_name"]) || get_in(fc_account, ["institution", "name"])

    mask = get_in(fc_account, ["last4"])
    account_type = map_fc_account_type(get_in(fc_account, ["subcategory"]))

    case find_existing_bank_account(tenant_id, institution_name, mask, account_type) do
      {:ok, existing} ->
        update_attrs = %{
          source_system: "stripe_financial_connections",
          source_id: fc_account["id"],
          institution_name: institution_name,
          status: :active
        }

        Logger.info("Adopting existing bank account with FC source values",
          bank_account_id: existing.id,
          institution: institution_name,
          mask: mask
        )

        existing
        |> Ash.Changeset.for_update(:update, update_attrs, authorize?: false, actor: actor)
        |> Ash.update(tenant: tenant_id, actor: actor)

      :not_found ->
        create_platform_bank_account(fc_account, tenant_id)
    end
  end

  defp create_platform_bank_account(fc_account, tenant_id) do
    with {:ok, _currency} <- TransactionTransformer.account_currency(fc_account),
         canonical <- TransactionTransformer.to_bank_account(fc_account, tenant_id: tenant_id),
         {:ok, %{bank_account: bank_account}} <-
           BankAccountService.create_with_gl_account(canonical, tenant_id) do
      {:ok, bank_account}
    else
      {:error, :currency_unavailable} ->
        case FcAccountLinkWorker.enqueue(fc_account["id"], tenant_id) do
          {:ok, pending} -> {:ok, pending}
          {:error, :transient, reason} -> {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp find_existing_bank_account(tenant_id, institution_name, mask, account_type) do
    case Banking.list_bank_accounts(tenant: tenant_id, authorize?: false) do
      {:ok, accounts} ->
        existing =
          Enum.find(accounts, fn acc ->
            acc.institution_name == institution_name &&
              acc.mask == mask &&
              acc.account_type == account_type
          end)

        if existing, do: {:ok, existing}, else: :not_found

      _ ->
        :not_found
    end
  end

  # Must match TransactionTransformer.map_account_type/1 for deduplication to work
  defp map_fc_account_type("checking"), do: "checking"
  defp map_fc_account_type("savings"), do: "savings"
  defp map_fc_account_type("credit_card"), do: "credit_card"
  defp map_fc_account_type("line_of_credit"), do: "line_of_credit"
  defp map_fc_account_type("mortgage"), do: "loan"
  defp map_fc_account_type(_), do: "other"
end
