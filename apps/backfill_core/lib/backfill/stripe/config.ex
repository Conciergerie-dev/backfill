# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Stripe.Config do
  @moduledoc """
  Runtime configuration for host-owned Stripe services.

  This module is for platform-owned Stripe behavior such as Financial
  Connections and hosted invoice checkout. Native connector packages receive
  their connection-scoped credentials through host services.
  """

  @doc """
  Returns the platform Stripe API key from runtime config or the environment.
  """
  def api_key do
    case Application.get_env(:backfill_core, :stripe_api_key) || System.get_env("STRIPE_API_KEY") do
      key when is_binary(key) ->
        key = String.trim(key)
        if key == "", do: nil, else: key

      _ ->
        nil
    end
  end

  @doc """
  Signing secret for hosted invoice payment events on the legacy billing endpoint.
  Keep the environment name stable for existing deployments.
  """
  def payment_webhook_secret do
    Application.get_env(:backfill_core, :stripe_billing_webhook_secret) ||
      System.get_env("STRIPE_BILLING_WEBHOOK_SECRET")
  end

  def api_key_configured?, do: not is_nil(api_key())

  @doc """
  Returns true when hosted invoice payment collection is enabled.
  """
  def payment_collection_enabled? do
    value =
      case Application.fetch_env(:backfill_core, :stripe_payment_collection_enabled) do
        {:ok, configured} -> configured
        :error -> System.get_env("STRIPE_PAYMENT_COLLECTION_ENABLED")
      end

    truthy?(value)
  end

  @doc """
  Returns the default hosted invoice payment link expiry in days.
  """
  def payment_link_expiry_days do
    value =
      Application.get_env(:backfill_core, :stripe_payment_link_expiry_days) ||
        System.get_env("STRIPE_PAYMENT_LINK_EXPIRY_DAYS")

    case value do
      days when is_integer(days) and days >= 0 ->
        days

      days when is_binary(days) ->
        case Integer.parse(days) do
          {parsed, ""} when parsed >= 0 -> parsed
          _ -> 30
        end

      _ ->
        30
    end
  end

  @doc """
  Returns the host-owned payment-link config expected by PaymentLinks.Service.
  """
  def payment_links_config do
    case api_key() do
      nil ->
        {:error, :stripe_not_configured}

      key ->
        {:ok,
         %{
           "api_key" => key,
           "enable_payment_collection" => payment_collection_enabled?(),
           "payment_link_expiry_days" => payment_link_expiry_days()
         }}
    end
  end

  def truthy?(value) when value in [true, "true", "TRUE", "1", 1, "yes", "YES", "on", "ON"],
    do: true

  def truthy?(_value), do: false
end
