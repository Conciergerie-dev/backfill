# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Extensions.PaymentLinks.Service do
  @moduledoc """
  Service for generating hosted invoice payment links.

  This service coordinates between:
  - Host-owned Stripe runtime configuration
  - The host-owned Stripe client for Checkout Session creation
  - Native PaymentLinks storage

  ## Usage

      # Generate a payment link for an invoice
      {:ok, schema} = Service.generate_payment_link(invoice, tenant)

      # Cancel an existing payment link
      :ok = Service.cancel_payment_link(invoice_id, tenant)

  ## Requirements

  - `STRIPE_API_KEY` configured
  - `STRIPE_PAYMENT_COLLECTION_ENABLED=true` for Backfill-hosted checkout links
  - Invoice must have a total amount > 0
  """

  alias Backfill.Extensions.PaymentLinks
  alias Backfill.Extensions.PaymentLinks.CheckoutAuthority
  alias Backfill.Extensions.PaymentLinks.Schema
  alias Backfill.MailDelivery
  alias Backfill.Money.Currency
  alias Backfill.Stripe.Client, as: StripeClient
  alias Backfill.Stripe.Config, as: StripeConfig
  alias Backfill.TokenSalts

  require Logger

  @token_verify_max_age 90 * 24 * 60 * 60

  @doc """
  Generates a hosted invoice payment link for the given invoice.

  Creates a signed Phoenix.Token encoding the tenant and invoice IDs,
  builds a public URL at `/pay/:token`, and stores the link metadata.

  ## Parameters
    - invoice: The invoice struct with id, total_amount, currency, document_number
    - tenant: The tenant struct with id

  ## Returns
    - `{:ok, %Schema{}}` with the payment link details
    - `{:error, reason}` if generation fails
  """
  def generate_payment_link(invoice, tenant, opts \\ []) do
    if Map.get(invoice, :source_system) == "stripe" do
      generate_stripe_hosted_link(invoice, tenant, opts)
    else
      generate_backfill_hosted_link(invoice, tenant, opts)
    end
  end

  defp generate_stripe_hosted_link(invoice, tenant, opts) do
    metadata = Map.get(invoice, :metadata) || %{}
    hosted_url = Map.get(metadata, "hosted_invoice_url")

    if hosted_url && hosted_url != "" do
      with :ok <- validate_invoice(invoice),
           {:ok, schema} <-
             Schema.new(%{
               url: hosted_url,
               status: "active",
               link_type: "stripe_hosted",
               created_at: DateTime.utc_now()
             }),
           {:ok, _} <- PaymentLinks.put_payment_link(tenant.id, invoice.id, schema, opts) do
        Logger.info("Generated Stripe-hosted payment link for invoice #{invoice.id}",
          tenant_id: tenant.id
        )

        {:ok, schema}
      else
        {:error, reason} = error ->
          Logger.warning(
            "Failed to generate Stripe-hosted link for invoice #{invoice.id}: #{inspect(reason)}",
            tenant_id: tenant.id
          )

          error
      end
    else
      generate_backfill_hosted_link(invoice, tenant, opts)
    end
  end

  defp generate_backfill_hosted_link(invoice, tenant, opts) do
    with {:ok, config} <- StripeConfig.payment_links_config(),
         :ok <- validate_payment_collection_enabled(config),
         :ok <- validate_invoice(invoice),
         expires_at <- payment_link_expires_at(config),
         {:ok, token} <- generate_token(tenant.id, invoice.id, expires_at),
         {:ok, url} <- build_payment_url(token),
         {:ok, schema} <- build_schema(token, url, expires_at),
         {:ok, _} <- PaymentLinks.put_payment_link(tenant.id, invoice.id, schema, opts) do
      Logger.info("Generated payment link for invoice #{invoice.id}",
        tenant_id: tenant.id
      )

      {:ok, schema}
    else
      {:error, reason} = error ->
        Logger.warning(
          "Failed to generate payment link for invoice #{invoice.id}: #{inspect(reason)}",
          tenant_id: tenant.id
        )

        error
    end
  end

  @doc """
  Cancels a payment link (local status update only — no Stripe API call needed).

  ## Parameters
    - invoice_id: The invoice UUID
    - tenant: The tenant struct

  ## Returns
    - `{:ok, :cancelled}` if successful
    - `{:error, reason}` if cancellation fails
  """
  def cancel_payment_link(invoice_id, tenant, opts \\ []) do
    with {:ok, payment_link} <- PaymentLinks.get_payment_link(tenant.id, invoice_id, opts),
         :ok <- validate_can_cancel(payment_link),
         {:ok, _} <- PaymentLinks.update_status(tenant.id, invoice_id, "cancelled", %{}, opts) do
      Logger.info("Cancelled payment link for invoice #{invoice_id}",
        tenant_id: tenant.id
      )

      {:ok, :cancelled}
    end
  end

  @doc """
  Checks if payment collection is properly configured for the tenant.

  ## Returns
    - `{:ok, config}` if configured
    - `{:error, reason}` if not configured
  """
  def check_configuration(_tenant_id) do
    with {:ok, config} <- StripeConfig.payment_links_config(),
         :ok <- validate_payment_collection_enabled(config) do
      {:ok, config}
    end
  end

  @doc """
  Sends the invoice payment link via email to the customer.

  If no payment link exists yet, auto-generates one first.

  ## Parameters
    - invoice: The invoice struct
    - tenant: The tenant struct
    - recipient_email: The email address to send to

  ## Returns
    - `{:ok, email}` if sent successfully
    - `{:error, reason}` if sending fails
  """
  def send_invoice_email(invoice, tenant, recipient_email) do
    with {:ok, payment_link} <- ensure_payment_link(invoice, tenant),
         :ok <- validate_active(payment_link) do
      email =
        Backfill.Emails.invoice_payment(recipient_email, %{
          merchant_name: tenant.name || tenant.legal_name,
          invoice_number: invoice.document_number,
          amount: invoice.total_amount,
          currency: invoice.currency,
          due_date: invoice.effective_date,
          payment_url: payment_link.url
        })

      MailDelivery.deliver(email)
    end
  end

  @doc """
  Returns the token salt used for signing payment tokens.
  """
  def token_salt, do: TokenSalts.salt!(:invoice_payment)

  @doc "Verifies a public payment token against the currently stored link before invoice access."
  def verify_payment_link(token) do
    # Phoenix belongs to the web application; resolve the module at runtime.
    token_module = Phoenix.Token

    with {:ok, %{tenant_id: tenant_id, invoice_id: invoice_id} = claims} <-
           token_module.verify(BackfillWeb.Endpoint, token_salt(), token,
             max_age: @token_verify_max_age
           ),
         {:ok, %Schema{token: ^token, link_type: "backfill"} = link} <-
           PaymentLinks.get_payment_link(tenant_id, invoice_id),
         :ok <- validate_public_expiry(Map.get(claims, :expires_at)),
         :ok <- validate_public_expiry(link.expires_at) do
      {:ok, claims, link}
    else
      {:error, reason} when reason in [:expired, :token_expired] -> {:error, :token_expired}
      _invalid -> {:error, :invalid_token}
    end
  end

  defp validate_public_expiry(nil), do: :ok

  defp validate_public_expiry(%DateTime{} = expiry) do
    if DateTime.compare(DateTime.utc_now(), expiry) == :lt,
      do: :ok,
      else: {:error, :token_expired}
  end

  defp validate_public_expiry(expiry) when is_binary(expiry) do
    case DateTime.from_iso8601(expiry) do
      {:ok, datetime, _offset} -> validate_public_expiry(datetime)
      _invalid -> {:error, :invalid_token}
    end
  end

  defp validate_public_expiry(_expiry), do: {:error, :invalid_token}

  # ============================================================================
  # Private - Token Generation
  # ============================================================================

  defp generate_token(tenant_id, invoice_id, expires_at) do
    # Use apply/3 to avoid compile-time dependency on Phoenix.Token
    # (which lives in backfill_app, not backfill_core)
    token =
      apply(Phoenix.Token, :sign, [
        BackfillWeb.Endpoint,
        token_salt(),
        %{
          tenant_id: tenant_id,
          invoice_id: invoice_id,
          nonce: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false),
          expires_at: datetime_to_iso(expires_at)
        },
        [max_age: token_max_age(expires_at)]
      ])

    {:ok, token}
  end

  defp build_payment_url(token) do
    {:ok, "#{endpoint_base_url()}/pay/#{token}"}
  end

  defp endpoint_base_url do
    url_config = Application.get_env(:backfill_app, BackfillWeb.Endpoint)[:url] || []
    scheme = Keyword.get(url_config, :scheme, "https")
    host = Keyword.get(url_config, :host, "localhost")
    port = Keyword.get(url_config, :port)

    case {scheme, port} do
      {"https", 443} -> "#{scheme}://#{host}"
      {"http", 80} -> "#{scheme}://#{host}"
      {_, nil} -> "#{scheme}://#{host}"
      {_, p} -> "#{scheme}://#{host}:#{p}"
    end
  end

  # ============================================================================
  # Private - Config
  # ============================================================================

  defp fetch_api_key(config) do
    case Map.get(config, :api_key) || Map.get(config, "api_key") do
      nil -> {:error, :api_key_not_configured}
      key -> {:ok, key}
    end
  end

  defp validate_payment_collection_enabled(config) do
    enabled =
      Map.get(config, :enable_payment_collection) ||
        Map.get(config, "enable_payment_collection", false)

    if StripeConfig.truthy?(enabled) do
      :ok
    else
      {:error, :payment_collection_not_enabled}
    end
  end

  # ============================================================================
  # Private - Validation
  # ============================================================================

  defp validate_invoice(invoice) do
    cond do
      is_nil(invoice.total_amount) ->
        {:error, :invoice_missing_amount}

      Decimal.compare(invoice.total_amount, Decimal.new(0)) != :gt ->
        {:error, :invoice_amount_must_be_positive}

      true ->
        :ok
    end
  end

  defp validate_can_cancel(%Schema{link_type: "stripe_hosted"}) do
    {:error, :cannot_cancel_stripe_hosted}
  end

  defp validate_can_cancel(payment_link) do
    case payment_link.status do
      "active" -> :ok
      "paid" -> {:error, :cannot_cancel_paid_link}
      "cancelled" -> {:error, :already_cancelled}
      "expired" -> {:error, :already_expired}
      _ -> {:error, :invalid_status}
    end
  end

  defp validate_active(payment_link) do
    if payment_link.status == "active" do
      :ok
    else
      {:error, :payment_link_not_active}
    end
  end

  # ============================================================================
  # Private - Schema Building
  # ============================================================================

  defp build_schema(token, url, expires_at) do
    Schema.new(%{
      token: token,
      url: url,
      status: "active",
      link_type: "backfill",
      expires_at: expires_at,
      created_at: DateTime.utc_now()
    })
  end

  defp payment_link_expires_at(config) do
    expiry_days = get_config_value(config, :payment_link_expiry_days, 30) |> trunc()

    if expiry_days > 0 do
      DateTime.utc_now() |> DateTime.add(expiry_days * 24 * 3600, :second)
    end
  end

  defp token_max_age(nil), do: :infinity

  defp token_max_age(%DateTime{} = expires_at) do
    expires_at
    |> DateTime.diff(DateTime.utc_now(), :second)
    |> max(1)
  end

  defp datetime_to_iso(nil), do: nil
  defp datetime_to_iso(%DateTime{} = datetime), do: DateTime.to_iso8601(datetime)

  # ============================================================================
  # Private - Helpers
  # ============================================================================

  defp get_config_value(config, key, default) do
    value = Map.get(config, key) || Map.get(config, to_string(key))

    case value do
      nil -> default
      "" -> default
      v -> v
    end
  end

  defp ensure_payment_link(invoice, tenant) do
    case PaymentLinks.get_payment_link(tenant.id, invoice.id) do
      {:ok, %Schema{status: "active"} = link} ->
        {:ok, link}

      _ ->
        # Auto-generate a new payment link
        generate_payment_link(invoice, tenant)
    end
  end

  @doc """
  Creates a Stripe Checkout Session for the given invoice.

  Called by the InvoicePayController when the customer clicks "Pay Now".

  ## Parameters
    - invoice: The invoice struct (with document_lines and customer loaded)
    - tenant_id: The tenant UUID
    - token: The payment link token (for success/cancel URLs)

  ## Returns
    - `{:ok, session}` with the Checkout Session data including redirect URL
    - `{:error, reason}` if creation fails
  """
  def create_checkout_session(invoice, tenant_id, token) do
    tenant = if match?(%{id: _}, invoice.tenant), do: invoice.tenant, else: nil

    with {:ok, _} <- if(tenant, do: {:ok, tenant}, else: {:error, :tenant_not_loaded}),
         {:ok, config} <- StripeConfig.payment_links_config(),
         :ok <- validate_payment_collection_enabled(config),
         {:ok, api_key} <- fetch_api_key(config),
         {:ok, claims, _link} <- verify_payment_link(token),
         true <-
           claims.tenant_id == tenant_id and claims.invoice_id == invoice.id and
             invoice.tenant_id == tenant_id and tenant.id == tenant_id do
      base_url = endpoint_base_url()
      line_items = build_checkout_line_items(invoice)

      params = %{
        mode: "payment",
        line_items: line_items,
        metadata: %{
          backfill_invoice_id: invoice.id,
          backfill_tenant_id: tenant_id,
          invoice_number: invoice.document_number
        },
        payment_intent_data: %{
          metadata: %{
            backfill_invoice_id: invoice.id,
            backfill_tenant_id: tenant_id
          }
        },
        success_url: "#{base_url}/pay/#{token}/success",
        cancel_url: "#{base_url}/pay/#{token}"
      }

      # Add customer email if available
      params =
        if invoice.customer && invoice.customer.email do
          Map.put(params, :customer_email, invoice.customer.email)
        else
          params
        end

      CheckoutAuthority.create_or_reuse_checkout_session(invoice, token, fn ->
        StripeClient.create_checkout_session(params, api_key)
      end)
    else
      {:error, _reason} = error -> error
      false -> {:error, :invalid_token}
    end
  end

  defp build_checkout_line_items(invoice) do
    currency = invoice.currency |> Currency.normalize_code!() |> String.downcase()

    if is_list(invoice.document_lines) and invoice.document_lines != [] do
      Enum.map(invoice.document_lines, fn line ->
        amount_minor =
          Currency.major_units_to_minor!(line.amount || Decimal.new(0), invoice.currency)

        %{
          price_data: %{
            currency: currency,
            product_data: %{
              name: line.description || "Line item"
            },
            unit_amount: amount_minor
          },
          quantity: max(to_integer(line.quantity), 1)
        }
      end)
    else
      # Fallback: single line item with the total amount
      [
        %{
          price_data: %{
            currency: currency,
            product_data: %{
              name: invoice_product_name(invoice)
            },
            unit_amount: Currency.major_units_to_minor!(invoice.total_amount, invoice.currency)
          },
          quantity: 1
        }
      ]
    end
  end

  defp invoice_product_name(invoice) do
    if invoice.document_number && invoice.document_number != "" do
      "Invoice #{invoice.document_number}"
    else
      "Invoice #{truncate_id(invoice.id)}"
    end
  end

  defp to_integer(nil), do: 1
  defp to_integer(%Decimal{} = d), do: Decimal.to_integer(Decimal.round(d, 0))
  defp to_integer(n) when is_integer(n), do: n
  defp to_integer(n) when is_float(n), do: round(n)
  defp to_integer(_), do: 1

  defp truncate_id(id) when is_binary(id), do: String.slice(id, 0, 8)
  defp truncate_id(id), do: "#{id}"
end
