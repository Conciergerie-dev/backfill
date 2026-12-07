# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.InvoiceEmailWorker do
  @moduledoc """
  Oban worker for sending invoice emails asynchronously.

  Generates a payment link (if needed), sends the invoice email,
  and logs an audit event on success.
  """
  use Oban.Worker,
    queue: :email,
    max_attempts: 5,
    tags: ["email", "invoice"]

  require Logger

  alias Backfill.{Audit, Tenants}
  alias Backfill.Domains.Finance
  alias Backfill.Extensions.PaymentLinks.Service

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{
          "tenant_id" => tenant_id,
          "invoice_id" => invoice_id,
          "recipient_email" => recipient_email
        }
      }) do
    with {:ok, invoice} <- load_invoice(invoice_id, tenant_id),
         {:ok, tenant} <- load_tenant(tenant_id),
         {:ok, _email} <- Service.send_invoice_email(invoice, tenant, recipient_email) do
      Audit.log(tenant_id, %{
        actor_type: "system",
        action: "invoice.email_sent",
        resource_type: "invoice",
        resource_id: invoice_id,
        summary: "Invoice emailed to #{recipient_email}"
      })

      :ok
    end
  end

  defp load_invoice(invoice_id, tenant_id) do
    case Finance.get_canonical_invoice(invoice_id,
           tenant: tenant_id,
           authorize?: false
         ) do
      {:ok, invoice} -> {:ok, invoice}
      {:error, _} -> {:cancel, :invoice_not_found}
    end
  end

  defp load_tenant(tenant_id) do
    {:ok, Tenants.get_tenant!(tenant_id)}
  rescue
    _ -> {:cancel, :tenant_not_found}
  end
end
