# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.InvoicePayController do
  @moduledoc """
  Public controller for hosted invoice payment pages.

  No authentication required — access is controlled via signed Phoenix.Token
  that encodes the tenant and invoice IDs. Customers open these pages to view
  invoice details and pay via Stripe Checkout.
  """
  use BackfillWeb, :controller

  alias Backfill.Domains.Document
  alias Backfill.Extensions.PaymentLinks.Service

  require Logger

  @doc """
  GET /pay/:token — render the hosted invoice page.
  """
  def show(conn, %{"token" => token}) do
    with {:ok, %{tenant_id: tid, invoice_id: iid}, payment_link} <-
           Service.verify_payment_link(token),
         {:ok, invoice} <- load_invoice(tid, iid),
         :ok <- validate_payable(invoice, payment_link) do
      lines = load_version_lines(invoice.id, tid)

      conn
      |> assign(:page_title, invoice_title(invoice))
      |> render(:show,
        invoice: invoice,
        customer: customer_for(invoice),
        lines: lines,
        tenant: invoice.tenant,
        token: token,
        payment_link: payment_link
      )
    else
      {:error, :token_expired} ->
        render(conn, :expired)

      {:error, :already_paid} ->
        with {:ok, %{tenant_id: tid, invoice_id: iid}, payment_link} <-
               Service.verify_payment_link(token),
             :ok <- validate_success_view(payment_link),
             {:ok, invoice} <- load_invoice(tid, iid) do
          render(conn, :paid, invoice: invoice, tenant: invoice.tenant)
        else
          _ -> render(conn, :not_found)
        end

      {:error, :cancelled} ->
        render(conn, :cancelled)

      {:error, _} ->
        render(conn, :not_found)
    end
  end

  @doc """
  POST /pay/:token/checkout — create a Stripe Checkout Session and redirect.
  """
  def checkout(conn, %{"token" => token}) do
    with {:ok, %{tenant_id: tid, invoice_id: iid}, payment_link} <-
           Service.verify_payment_link(token),
         {:ok, invoice} <- load_invoice(tid, iid),
         :ok <- validate_payable(invoice, payment_link),
         {:ok, session} <- Service.create_checkout_session(invoice, tid, token) do
      redirect(conn, external: session["url"])
    else
      {:error, :already_paid} ->
        conn
        |> put_flash(:info, "This invoice has already been paid.")
        |> redirect(to: "/pay/#{token}")

      {:error, reason} ->
        Logger.warning("[InvoicePay] Checkout session creation failed: #{inspect(reason)}")

        conn
        |> put_flash(:error, "Unable to process payment. Please try again.")
        |> redirect(to: "/pay/#{token}")
    end
  end

  @doc """
  GET /pay/:token/success — post-payment confirmation page.
  """
  def success(conn, %{"token" => token}) do
    with {:ok, %{tenant_id: tid, invoice_id: iid}, payment_link} <-
           Service.verify_payment_link(token),
         :ok <- validate_success_view(payment_link),
         {:ok, invoice} <- load_invoice(tid, iid) do
      render(conn, :success, invoice: invoice, tenant: invoice.tenant)
    else
      {:error, :token_expired} ->
        render(conn, :expired)

      _ ->
        render(conn, :not_found)
    end
  end

  # ============================================================================
  # Private
  # ============================================================================

  defp load_invoice(tenant_id, invoice_id) do
    require Ash.Query

    case Backfill.Resources.Finance.Invoice
         |> Ash.Query.for_read(:read, %{}, authorize?: false, tenant: tenant_id)
         |> Ash.Query.filter(id == ^invoice_id)
         |> Ash.Query.load([:customer, :tenant, :document_lines])
         |> Ash.read_one() do
      {:ok, nil} -> {:error, :not_found}
      {:ok, invoice} -> {:ok, invoice}
      {:error, reason} -> {:error, reason}
    end
  end

  defp load_version_lines(invoice_id, tenant_id) do
    case Document.list_document_versions(invoice_id, tenant: tenant_id) do
      {:ok, versions} ->
        latest = Enum.find(versions, & &1.latest) || List.first(versions)
        payload = if latest, do: latest.payload || %{}, else: %{}
        payload["lines"] || []

      _ ->
        []
    end
  end

  defp validate_payable(invoice, payment_link) do
    cond do
      payment_link.status == "cancelled" ->
        {:error, :cancelled}

      payment_link.status == "expired" ->
        {:error, :token_expired}

      expired?(payment_link.expires_at) ->
        {:error, :token_expired}

      payment_link.status == "paid" || invoice.payment_status == :paid ->
        {:error, :already_paid}

      true ->
        :ok
    end
  end

  defp validate_success_view(payment_link) do
    cond do
      payment_link.status in ["cancelled", "expired"] ->
        {:error, :not_found}

      expired?(payment_link.expires_at) ->
        {:error, :token_expired}

      true ->
        :ok
    end
  end

  defp expired?(nil), do: false
  defp expired?(%DateTime{} = dt), do: DateTime.compare(DateTime.utc_now(), dt) == :gt

  defp expired?(str) when is_binary(str) do
    case DateTime.from_iso8601(str) do
      {:ok, dt, _} -> DateTime.compare(DateTime.utc_now(), dt) == :gt
      _ -> false
    end
  end

  defp expired?(_), do: false

  defp customer_for(invoice) do
    if Ecto.assoc_loaded?(invoice.customer), do: invoice.customer, else: nil
  end

  defp invoice_title(invoice) do
    if invoice.document_number do
      "Invoice #{invoice.document_number}"
    else
      "Invoice"
    end
  end
end
