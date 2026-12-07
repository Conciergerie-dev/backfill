# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.InvoiceSettlementGuardTest do
  use BackfillWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Backfill.Domains.{Finance, Ledger, Platform}
  alias Backfill.Inbound.Finance.{InvoiceWorkflow, PaymentWorkflow}
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalMutation, CanonicalVersion, DocumentEdge}
  alias Backfill.Resources.Finance.Invoice
  alias Backfill.TenantsFixtures

  setup [:register_and_log_in_user]

  setup context do
    tenant = context.tenant
    TenantsFixtures.create_default_chart(tenant.id)

    accounts =
      Ledger.list_canonical_accounts!(tenant: tenant.id, authorize?: false)
      |> Map.new(&{&1.slot, &1})

    customer =
      Finance.create_canonical_customer!(
        %{
          tenant_id: tenant.id,
          canonical: %{
            "source_system" => "test",
            "source_id" => Ecto.UUID.generate(),
            "name" => "Synthetic settled customer",
            "currency" => "USD"
          }
        },
        tenant: tenant.id,
        actor: context.conn.assigns.actor
      )

    connection =
      Platform.create_connection!(
        %{
          connector: "test",
          connection_id: Ecto.UUID.generate(),
          label: "Synthetic settlement fixture",
          config: %{}
        },
        tenant: tenant.id,
        actor: context.conn.assigns.actor
      )

    source_id = Ecto.UUID.generate()

    payload = %{
      "invoice_id" => source_id,
      "source_system" => "ui",
      "connection_id" => connection.id,
      "customer_id" => customer.id,
      "document_number" => source_id,
      "currency" => "USD",
      "total_amount" => "100.00",
      "status" => "draft",
      "document_date" => "2026-10-09",
      "lines" => [
        %{
          "line_key" => "synthetic",
          "line_ref" => "synthetic",
          "description" => "Synthetic service",
          "amount" => "100.00",
          "account_id" => accounts["revenue"].id
        }
      ]
    }

    assert {:ok, created} =
             InvoiceWorkflow.process(tenant, payload, workflow_options(context, :create))

    invoice =
      Finance.get_canonical_invoice!(created.document_id,
        tenant: tenant.id,
        actor: context.conn.assigns.actor
      )

    assert {:ok, invoice} =
             InvoiceWorkflow.post(tenant, invoice, workflow_options(context, :post))

    %{invoice: invoice, customer: customer, cash: accounts["cash"]}
  end

  for {amount, status} <- [{"40", :partially_paid}, {"100", :paid}] do
    @amount amount
    @status status
    test "#{status} invoice hides removal actions and rejects forged events without changing settlements",
         context do
      payload = %{
        "amount" => @amount,
        "currency" => "USD",
        "status" => "completed",
        "customer_id" => context.customer.id,
        "deposit_to_account_id" => context.cash.id,
        "occurred_at" => "2026-10-09T00:00:00Z",
        "payment_method" => "check",
        "allocations" => [%{"invoice_id" => context.invoice.id, "amount" => @amount}],
        "metadata" => %{}
      }

      assert {:ok, _payment} =
               PaymentWorkflow.process(
                 context.tenant,
                 payload,
                 workflow_options(context, :create)
               )

      before = settlement_state(context.tenant.id, context.invoice.id)
      assert before.invoice.payment_status == @status
      assert Decimal.eq?(before.invoice.amount_paid, @amount)
      assert [edge] = before.edges
      assert edge.metadata["application_status"] == "active"

      {:ok, view, _html} = live(context.conn, "/invoices/#{context.invoice.id}")
      refute has_element?(view, "[phx-click='void_invoice']")
      refute has_element?(view, "[phx-click='delete_invoice']")

      for event <- ["void_invoice", "delete_invoice"] do
        assert render_click(view, event, %{}) =~ "Remove payments or credits"
        assert settlement_state(context.tenant.id, context.invoice.id) == before
        refute has_element?(view, "[phx-click='void_invoice']")
        refute has_element?(view, "[phx-click='delete_invoice']")
      end
    end
  end

  defp workflow_options(context, action) do
    key = Ecto.UUID.generate()

    [
      actor: context.conn.assigns.actor,
      quarantine?: false,
      reactor_async?: false,
      actor_provenance: [
        surface: :ui,
        action: action,
        idempotency_key: key,
        correlation_id: key,
        executor_id: "InvoiceSettlementGuardTest:#{action}"
      ]
    ]
  end

  defp settlement_state(tenant_id, invoice_id) do
    Repo.with_tenant(tenant_id, fn ->
      invoice =
        Repo.get!(Invoice, invoice_id)
        |> Map.take([:approval_status, :payment_status, :amount_paid, :balance_due])

      edges =
        Repo.all(
          from(edge in DocumentEdge,
            where:
              edge.tenant_id == ^tenant_id and
                edge.target_document_id == ^invoice_id and edge.edge_type == :settles,
            order_by: edge.id
          )
        )

      versions =
        Repo.all(
          from(version in CanonicalVersion,
            where:
              version.tenant_id == ^tenant_id and
                version.document_id == ^invoice_id,
            order_by: version.id,
            select: version.id
          )
        )

      mutations =
        Repo.all(
          from(mutation in CanonicalMutation,
            where:
              mutation.tenant_id == ^tenant_id and
                mutation.document_id == ^invoice_id,
            order_by: mutation.id,
            select: mutation.id
          )
        )

      %{invoice: invoice, edges: edges, versions: versions, mutations: mutations}
    end)
  end
end
