# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.BillingWebhookController do
  @moduledoc """
  Handles hosted invoice payment events at the legacy platform billing URL.
  SaaS subscription events are acknowledged without changing tenants or sending mail.

  This endpoint uses a single platform-level webhook secret,
  not per-tenant connection secrets.
  """
  use BackfillWeb, :controller

  alias Backfill.Extensions.PaymentLinks.Webhook, as: PaymentLinkWebhook
  alias Backfill.Stripe.Config, as: StripeConfig
  alias Backfill.Stripe.Signature
  alias Backfill.Webhooks.ProcessedWebhookEvent

  require Logger

  def handle(conn, _params) do
    raw_body = conn.assigns[:raw_body]
    signature_header = get_req_header(conn, "stripe-signature") |> List.first()
    webhook_secret = StripeConfig.payment_webhook_secret()

    cond do
      is_nil(raw_body) ->
        conn |> put_status(:bad_request) |> json(%{error: "Missing body"})

      is_nil(signature_header) ->
        conn |> put_status(:bad_request) |> json(%{error: "Missing signature"})

      is_nil(webhook_secret) or webhook_secret == "" ->
        Logger.error("[BillingWebhook] STRIPE_BILLING_WEBHOOK_SECRET not configured")
        conn |> put_status(:internal_server_error) |> json(%{error: "Webhook not configured"})

      true ->
        case Signature.verify(raw_body, signature_header, webhook_secret) do
          {:ok, timestamp} ->
            process_verified_event(conn, raw_body, timestamp)

          {:error, reason} ->
            Logger.warning("[BillingWebhook] Signature verification failed: #{inspect(reason)}")
            conn |> put_status(:unauthorized) |> json(%{error: "Invalid signature"})
        end
    end
  end

  defp process_verified_event(conn, raw_body, timestamp) do
    case Jason.decode(raw_body) do
      {:ok, event} ->
        dispatch_verified_event(conn, event, raw_body, timestamp)

      {:error, %Jason.DecodeError{} = reason} ->
        Logger.warning("[BillingWebhook] Invalid JSON payload: #{Exception.message(reason)}")
        conn |> put_status(:bad_request) |> json(%{error: "Invalid JSON"})
    end
  end

  defp dispatch_verified_event(conn, event, raw_body, timestamp) do
    case PaymentLinkWebhook.process_verified(event, raw_body, timestamp) do
      :not_payment_link ->
        receive_and_process(conn, event)

      {:ok, result} ->
        receive_payment_link(conn, event, result)

      {:error, {:retryable, reason}} ->
        Logger.error("[BillingWebhook] Payment-link processing is retryable: #{inspect(reason)}")
        conn |> put_status(:internal_server_error) |> json(%{error: "processing_failed"})

      {:error, reason} ->
        Logger.warning("[BillingWebhook] Payment-link delivery rejected: #{inspect(reason)}")
        receive_failed_payment_link(conn, event)
    end
  end

  defp receive_payment_link(conn, %{"id" => stripe_event_id}, _result) do
    event_id = "stripe_billing:#{stripe_event_id}"

    case ProcessedWebhookEvent.receive_event(event_id) do
      {:ok, _state} ->
        mark_processed(conn, event_id)

      {:error, _reason} ->
        conn |> put_status(:internal_server_error) |> json(%{error: "Dedup failed"})
    end
  end

  defp receive_payment_link(conn, _event, _result),
    do: conn |> put_status(:bad_request) |> json(%{error: "Missing event id"})

  defp receive_failed_payment_link(conn, %{"id" => stripe_event_id}) do
    event_id = "stripe_billing:#{stripe_event_id}"

    case ProcessedWebhookEvent.receive_event(event_id) do
      {:ok, _state} ->
        mark_failed(conn, event_id)

      {:error, _reason} ->
        conn |> put_status(:internal_server_error) |> json(%{error: "Dedup failed"})
    end
  end

  defp receive_failed_payment_link(conn, _event),
    do: conn |> put_status(:bad_request) |> json(%{error: "Missing event id"})

  defp receive_and_process(conn, %{"id" => stripe_event_id} = event)
       when is_binary(stripe_event_id) and stripe_event_id != "" do
    event_id = "stripe_billing:#{stripe_event_id}"

    case ProcessedWebhookEvent.receive_event(event_id) do
      {:ok, %{status: status}} when status in ["processed", "failed"] ->
        Logger.info("[BillingWebhook] Ignoring terminal replay",
          event_id: event_id,
          stripe_event_id: stripe_event_id,
          status: status,
          event_type: event["type"]
        )

        conn |> put_status(:ok) |> json(%{received: true, status: "replay_ignored"})

      {:ok, _state} ->
        mark_processed(conn, event_id)

      {:error, reason} ->
        Logger.error("[BillingWebhook] Failed to record webhook receipt",
          event_id: event_id,
          reason: inspect(reason)
        )

        conn |> put_status(:internal_server_error) |> json(%{error: "Dedup failed"})
    end
  end

  defp receive_and_process(conn, _event) do
    conn |> put_status(:bad_request) |> json(%{error: "Missing event id"})
  end

  defp mark_processed(conn, event_id) do
    case ProcessedWebhookEvent.mark_processed(event_id) do
      :ok ->
        conn |> put_status(:ok) |> json(%{received: true, status: "processed"})

      {:error, reason} ->
        Logger.error("[BillingWebhook] Failed to mark event processed",
          event_id: event_id,
          reason: inspect(reason)
        )

        conn |> put_status(:internal_server_error) |> json(%{error: "Dedup update failed"})
    end
  end

  defp mark_failed(conn, event_id) do
    case ProcessedWebhookEvent.mark_failed(event_id) do
      :ok ->
        # Return 200 to avoid Stripe retries for non-transient failures.
        conn
        |> put_status(:ok)
        |> json(%{received: true, status: "processing_failed", warning: "processing_failed"})

      {:error, reason} ->
        Logger.error("[BillingWebhook] Failed to mark event failed",
          event_id: event_id,
          reason: inspect(reason)
        )

        conn |> put_status(:internal_server_error) |> json(%{error: "Dedup update failed"})
    end
  end
end
