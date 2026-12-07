# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Extensions.PaymentLinks do
  @moduledoc """
  Built-in payment links for hosted invoice payment pages.

  Generate shareable payment URLs
  for invoices created in Backfill. Customers see a branded invoice page
  and pay via Stripe Checkout.

  ## Features

  - Generate hosted invoice payment pages from invoice detail views
  - Send invoice payment links via email
  - Track payment status via webhooks
  - Copy payment links to clipboard

  ## Requirements

  - `STRIPE_API_KEY`
  - `STRIPE_PAYMENT_COLLECTION_ENABLED=true`
  """

  alias Backfill.Extensions.DataStore
  alias Backfill.Extensions.PaymentLinks.Schema
  alias Backfill.Stripe.Config, as: StripeConfig

  @extension_key :payment_links

  # ============================================================================
  # Auto-Enable Logic
  # ============================================================================

  @doc """
  Returns true when host payment collection is configured.

  PaymentLinks is auto-enabled when:
  - host-owned Stripe checkout is configured
  - payment collection is explicitly enabled
  """
  def auto_enabled?(_tenant_id) do
    StripeConfig.api_key_configured?() and StripeConfig.payment_collection_enabled?()
  end

  # ============================================================================
  # Public API (used by Service and UI)
  # ============================================================================

  @doc """
  Returns the extension key.
  """
  def extension_key, do: @extension_key

  @doc """
  Get payment link data for an invoice.

  ## Parameters
    - tenant_id: The tenant UUID
    - invoice_id: The invoice UUID

  ## Returns
    - `{:ok, %Schema{}}` if found
    - `{:error, :not_found}` if no payment link exists
  """
  def get_payment_link(tenant_id, invoice_id, opts \\ []) do
    case DataStore.get(
           @extension_key,
           :invoice,
           invoice_id,
           tenant_id,
           Keyword.put(opts, :schema, Schema)
         ) do
      {:ok, %Schema{} = schema} -> {:ok, schema}
      {:ok, data} when is_map(data) -> Schema.new(data)
      error -> error
    end
  end

  @doc """
  Store payment link data for an invoice.

  ## Parameters
    - tenant_id: The tenant UUID
    - invoice_id: The invoice UUID
    - schema: The PaymentLinks.Schema struct

  ## Returns
    - `{:ok, record}` if successful
    - `{:error, reason}` if validation or storage fails
  """
  def put_payment_link(tenant_id, invoice_id, %Schema{} = schema, opts \\ []) do
    DataStore.put(@extension_key, :invoice, invoice_id, tenant_id, Schema.to_map(schema), opts)
  end

  @doc """
  Update payment link status.

  ## Parameters
    - tenant_id: The tenant UUID
    - invoice_id: The invoice UUID
    - status: New status ("active", "paid", "expired", "cancelled")
    - extra_attrs: Additional attributes to update

  ## Returns
    - `{:ok, record}` if successful
    - `{:error, reason}` if update fails
  """
  def update_status(tenant_id, invoice_id, status, extra_attrs \\ %{}, opts \\ []) do
    updates = Map.merge(extra_attrs, %{"status" => status})
    DataStore.update(@extension_key, :invoice, invoice_id, tenant_id, updates, opts)
  end

  @doc """
  Delete payment link data for an invoice.
  """
  def delete_payment_link(tenant_id, invoice_id) do
    DataStore.delete(@extension_key, :invoice, invoice_id, tenant_id)
  end

  @doc """
  List all payment links for a tenant by status.

  ## Parameters
    - tenant_id: The tenant UUID
    - status: Filter by status (optional)

  ## Returns
    - `{:ok, [records]}` list of extension data records
  """
  def list_payment_links(tenant_id, opts \\ []) do
    DataStore.list(@extension_key, :invoice, tenant_id, opts)
  end

  # ============================================================================
  # Invoice Payment State
  # ============================================================================

  @doc """
  Checks if a payment link can be generated for the invoice.

  Returns true if:
  - Invoice status is open (finalized, ready for payment)
  - No active payment link exists
  - Payment collection is enabled in Stripe connector
  """
  def can_generate_link?(record, tenant) do
    approval_status = Map.get(record, :approval_status) || Map.get(record, "approval_status")
    payment_status = Map.get(record, :payment_status) || Map.get(record, "payment_status")
    source_system = Map.get(record, :source_system) || Map.get(record, "source_system")

    open? =
      to_string(approval_status) == "approved" and
        to_string(payment_status) in ["unpaid", "partially_paid"]

    open? and
      not has_active_link?(record, tenant) and
      (source_system == "stripe" or payment_collection_enabled?(tenant.id))
  end

  @doc """
  Checks if an active payment link exists for the invoice.
  """
  def has_active_link?(record, tenant) do
    invoice_id = Map.get(record, :id) || Map.get(record, "id")

    case get_payment_link(tenant.id, invoice_id) do
      {:ok, %Schema{status: "active"}} -> true
      _ -> false
    end
  end

  @doc """
  Checks if any payment link exists for the invoice.
  """
  def has_payment_link?(record, tenant) do
    invoice_id = Map.get(record, :id) || Map.get(record, "id")

    case get_payment_link(tenant.id, invoice_id) do
      {:ok, %Schema{}} -> true
      _ -> false
    end
  end

  @doc """
  Returns the payment link URL for client-side clipboard copy.
  """
  def get_payment_link_url(record, tenant) do
    invoice_id = Map.get(record, :id) || Map.get(record, "id")

    case get_payment_link(tenant.id, invoice_id) do
      {:ok, %Schema{url: url, status: "active"}} -> url
      _ -> nil
    end
  end

  # ============================================================================
  # Private Helpers
  # ============================================================================

  defp payment_collection_enabled?(_tenant_id), do: StripeConfig.payment_collection_enabled?()
end
