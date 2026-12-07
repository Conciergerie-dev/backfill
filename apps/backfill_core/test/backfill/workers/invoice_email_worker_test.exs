# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.InvoiceEmailWorkerTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Backfill.FinanceFixtures
  import Backfill.TenantsFixtures

  alias Backfill.Extensions.PaymentLinks
  alias Backfill.Extensions.PaymentLinks.Schema
  alias Backfill.Repo
  alias Backfill.Workers.InvoiceEmailWorker

  setup do
    tenant = tenant_fixture()
    Repo.put_tenant(tenant.id)

    {:ok, invoice} =
      create_canonical_invoice(
        %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "INV-#{System.unique_integer([:positive])}",
          document_type: "finance.invoice",
          document_number: "INV-001",
          currency: "USD",
          total_amount: Decimal.new("500.00"),
          effective_date: ~D[2026-04-01]
        },
        tenant: tenant.id
      )

    # Pre-create a payment link so send_invoice_email doesn't need Stripe
    {:ok, schema} =
      Schema.new(%{
        token: "test_token_#{System.unique_integer([:positive])}",
        url: "https://example.com/pay/test-token",
        status: "active"
      })

    {:ok, _} = PaymentLinks.put_payment_link(tenant.id, invoice.id, schema)

    %{tenant: tenant, invoice: invoice}
  end

  describe "perform/1" do
    test "sends email and logs audit event", %{tenant: tenant, invoice: invoice} do
      job = %Oban.Job{
        args: %{
          "tenant_id" => tenant.id,
          "invoice_id" => invoice.id,
          "recipient_email" => "customer@example.com"
        }
      }

      assert :ok = InvoiceEmailWorker.perform(job)

      # Verify audit log was enqueued
      assert_enqueued(
        worker: Backfill.Workers.AuditLogWorker,
        args: %{
          action: "invoice.email_sent",
          resource_type: "invoice",
          resource_id: invoice.id,
          summary: "Invoice emailed to customer@example.com"
        }
      )
    end

    test "cancels when invoice not found", %{tenant: tenant} do
      job = %Oban.Job{
        args: %{
          "tenant_id" => tenant.id,
          "invoice_id" => Ecto.UUID.generate(),
          "recipient_email" => "customer@example.com"
        }
      }

      assert {:cancel, :invoice_not_found} = InvoiceEmailWorker.perform(job)
    end

    test "cancels when tenant not found", %{invoice: invoice} do
      job = %Oban.Job{
        args: %{
          "tenant_id" => Ecto.UUID.generate(),
          "invoice_id" => invoice.id,
          "recipient_email" => "customer@example.com"
        }
      }

      assert {:cancel, _reason} = InvoiceEmailWorker.perform(job)
    end
  end
end
