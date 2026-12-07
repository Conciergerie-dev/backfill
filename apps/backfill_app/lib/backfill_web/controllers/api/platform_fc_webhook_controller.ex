# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.PlatformFcWebhookController do
  @moduledoc """
  Handles platform Stripe Financial Connections webhooks.
  """

  use BackfillWeb, :controller

  import Ecto.Query

  alias Backfill.Repo
  alias Backfill.Resources.Finance.BankAccount
  alias Backfill.Stripe.FinancialConnections.Client, as: StripeClient
  alias Backfill.Stripe.FinancialConnections.EventHandler
  alias Backfill.Stripe.Signature
  alias Backfill.Tenants
  alias Backfill.Webhooks.ProcessedWebhookEvent

  require Logger

  def handle(conn, _params) do
    raw_body = conn.assigns[:raw_body]
    signature_header = get_req_header(conn, "stripe-signature") |> List.first()
    webhook_secret = platform_webhook_secret()

    cond do
      is_nil(raw_body) ->
        respond(conn, :bad_request, %{error: "Missing body"})

      is_nil(signature_header) ->
        respond(conn, :bad_request, %{error: "Missing stripe-signature header"})

      is_nil(webhook_secret) or webhook_secret == "" ->
        Logger.error("[PlatformFCWebhook] STRIPE_PLATFORM_WEBHOOK_SECRET not configured")
        respond(conn, :internal_server_error, %{error: "Webhook not configured"})

      true ->
        verify_and_process(conn, raw_body, signature_header, webhook_secret)
    end
  end

  defp verify_and_process(conn, raw_body, signature_header, webhook_secret) do
    case Signature.verify(raw_body, signature_header, webhook_secret) do
      {:ok, _timestamp} ->
        case Jason.decode(raw_body) do
          {:ok, event} ->
            process_event(conn, event)

          {:error, reason} ->
            respond(conn, :bad_request, %{error: "Invalid JSON", detail: inspect(reason)})
        end

      {:error, reason} ->
        Logger.warning("[PlatformFCWebhook] Signature verification failed",
          reason: inspect(reason)
        )

        respond(conn, :unauthorized, %{error: "Invalid signature"})
    end
  end

  defp process_event(conn, event) do
    cond do
      prod?() and event["livemode"] != true ->
        Logger.info("[PlatformFCWebhook] Ignoring test-mode event in prod",
          event_id: event["id"],
          event_type: event["type"]
        )

        respond(conn, :ok, %{received: true, status: "livemode_ignored"})

      missing_event_id?(event) ->
        respond(conn, :bad_request, %{error: "Missing event id"})

      true ->
        event_id = event["id"]

        case ProcessedWebhookEvent.receive_event(event_id) do
          {:ok, %{status: "processed"}} ->
            Logger.info("[PlatformFCWebhook] Ignoring processed replay",
              event_id: event_id,
              event_type: event["type"]
            )

            respond(conn, :ok, %{received: true, status: "replay_ignored"})

          {:ok, _state} ->
            route_event(conn, event)

          {:error, reason} ->
            Logger.error("[PlatformFCWebhook] Failed to record webhook receipt",
              event_id: event_id,
              reason: inspect(reason)
            )

            respond(conn, :internal_server_error, %{error: "Dedup failed"})
        end
    end
  end

  defp route_event(conn, event) do
    event_id = event["id"]

    with {:ok, fc_account_id} <- fc_account_id(event),
         {:ok, tenant_id} <- resolve_tenant_id(event, fc_account_id) do
      tenant = %{id: tenant_id}
      event |> call_handler(tenant) |> handle_handler_result(conn, event_id)
    else
      {:error, :permanent, reason} ->
        mark_failed_and_ack(conn, event_id, reason)

      {:error, :transient, reason} ->
        Logger.error("[PlatformFCWebhook] Transient FC routing failure",
          event_id: event_id,
          reason: inspect(reason)
        )

        respond(conn, :internal_server_error, %{error: "Webhook routing failed"})
    end
  end

  defp handle_handler_result({:ok, _result}, conn, event_id) do
    case ProcessedWebhookEvent.mark_processed(event_id) do
      :ok ->
        respond(conn, :ok, %{received: true, status: "processed"})

      {:error, reason} ->
        Logger.error("[PlatformFCWebhook] Failed to mark event processed",
          event_id: event_id,
          reason: inspect(reason)
        )

        respond(conn, :internal_server_error, %{error: "Dedup update failed"})
    end
  end

  defp handle_handler_result({:error, :permanent, reason}, conn, event_id) do
    mark_failed_and_ack(conn, event_id, reason)
  end

  defp handle_handler_result({:error, :transient, reason}, conn, event_id) do
    Logger.error("[PlatformFCWebhook] Transient FC handler failure",
      event_id: event_id,
      reason: inspect(reason)
    )

    respond(conn, :internal_server_error, %{error: "Webhook processing failed"})
  end

  defp call_handler(event, tenant) do
    event_handler().handle_event(event, tenant: tenant, source: :webhook)
  rescue
    exception ->
      {:error, :transient, {exception, __STACKTRACE__}}
  catch
    kind, reason ->
      {:error, :transient, {kind, reason}}
  end

  defp mark_failed_and_ack(conn, event_id, reason) do
    Logger.info("[PlatformFCWebhook] Permanently ignoring FC event",
      event_id: event_id,
      reason: inspect(reason)
    )

    case ProcessedWebhookEvent.mark_failed(event_id) do
      :ok ->
        respond(conn, :ok, %{received: true, status: "failed", reason: inspect(reason)})

      {:error, update_reason} ->
        Logger.error("[PlatformFCWebhook] Failed to mark event failed",
          event_id: event_id,
          reason: inspect(update_reason)
        )

        respond(conn, :internal_server_error, %{error: "Dedup update failed"})
    end
  end

  defp fc_account_id(event) do
    case get_in(event, ["data", "object", "id"]) do
      id when is_binary(id) and id != "" -> {:ok, id}
      _ -> {:error, :permanent, :missing_fc_account_id}
    end
  end

  defp resolve_tenant_id(%{"type" => "financial_connections.account.created"} = event, _id) do
    with {:ok, customer_id} <- account_holder_customer_id(event),
         {:ok, api_key} <- platform_api_key(),
         {:ok, customer} <- fetch_platform_customer(customer_id, api_key) do
      tenant_id_from_customer(customer)
    end
  end

  defp resolve_tenant_id(_event, fc_account_id),
    do: resolve_tenant_id_from_bank_account(fc_account_id)

  defp resolve_tenant_id_from_bank_account(fc_account_id) do
    # The discovery policy covers tenants. Banking records are only visible in
    # their own tenant scope, including when a webhook has been authenticated.
    matches =
      Tenants.list_ids()
      |> Stream.filter(fn tenant_id ->
        Repo.with_tenant(tenant_id, fn ->
          Repo.exists?(
            from(a in BankAccount,
              where: a.tenant_id == ^tenant_id,
              where:
                a.source_system == "stripe_financial_connections" and
                  a.source_id == ^fc_account_id
            )
          )
        end)
      end)
      |> Enum.take(2)

    case matches do
      [tenant_id] -> {:ok, tenant_id}
      [] -> {:error, :permanent, :bank_account_not_found}
      [_first, _second] -> {:error, :permanent, :ambiguous_bank_account}
    end
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, :transient, error}
  end

  defp account_holder_customer_id(event) do
    case get_in(event, ["data", "object", "account_holder", "customer"]) do
      id when is_binary(id) and id != "" -> {:ok, id}
      _ -> {:error, :permanent, :missing_account_holder_customer}
    end
  end

  defp platform_api_key do
    case System.get_env("STRIPE_API_KEY") do
      key when is_binary(key) and key != "" -> {:ok, key}
      _ -> {:error, :transient, :stripe_api_key_not_configured}
    end
  end

  defp fetch_platform_customer(customer_id, api_key) do
    case StripeClient.get_customer(customer_id, api_key) do
      {:ok, customer} when is_map(customer) ->
        {:ok, customer}

      {:error, :not_found} ->
        {:error, :permanent, :account_holder_customer_not_found}

      {:error, reason} ->
        {:error, :transient, reason}
    end
  end

  defp tenant_id_from_customer(customer) do
    case get_in(customer, ["metadata", "tenant_id"]) do
      tenant_id when is_binary(tenant_id) and tenant_id != "" ->
        case Ecto.UUID.cast(tenant_id) do
          {:ok, uuid} -> {:ok, uuid}
          :error -> {:error, :permanent, :invalid_tenant_id_metadata}
        end

      _ ->
        {:error, :permanent, :missing_tenant_id_metadata}
    end
  end

  defp missing_event_id?(event) do
    event_id = Map.get(event, "id")
    not is_binary(event_id) or event_id == ""
  end

  defp event_handler do
    Application.get_env(:backfill_core, :stripe_fc_event_handler, EventHandler)
  end

  defp platform_webhook_secret do
    Application.get_env(:backfill_core, :stripe_platform_webhook_secret) ||
      System.get_env("STRIPE_PLATFORM_WEBHOOK_SECRET")
  end

  defp prod?, do: Application.get_env(:backfill_core, :environment) == :prod

  defp respond(conn, status, body) do
    conn
    |> put_status(status)
    |> json(body)
  end
end
