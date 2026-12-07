# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.PaymentLinksComponentsTest do
  use BackfillWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Backfill.Actor
  alias Backfill.Extensions.PaymentLinks
  alias Backfill.Extensions.PaymentLinks.Schema
  alias Backfill.Workers.InvoiceEmailWorker
  alias BackfillWeb.Canonical.InvoiceLive
  alias BackfillWeb.Components.RecordPage
  alias BackfillWeb.Extensions.PaymentLinksComponents

  setup [:register_and_log_in_user]

  setup %{tenant: tenant} do
    config =
      Map.new([:stripe_api_key, :stripe_payment_collection_enabled], fn key ->
        {key, Application.get_env(:backfill_core, key)}
      end)

    Application.put_env(:backfill_core, :stripe_api_key, "sk_test_payment_links")
    Application.put_env(:backfill_core, :stripe_payment_collection_enabled, true)

    on_exit(fn ->
      Enum.each(config, fn
        {key, nil} -> Application.delete_env(:backfill_core, key)
        {key, value} -> Application.put_env(:backfill_core, key, value)
      end)
    end)

    invoice = %{
      id: Ecto.UUID.generate(),
      tenant_id: tenant.id,
      approval_status: :approved,
      payment_status: :unpaid,
      currency: "USD"
    }

    %{invoice: invoice}
  end

  test "invoice links render directly in the built-in record page", %{
    conn: conn,
    tenant: tenant,
    invoice: invoice
  } do
    html =
      render_component(&RecordPage.record_page/1,
        tenant: tenant,
        actor: conn.assigns.actor,
        record: invoice,
        resource_type: :invoice,
        display_id: "INV-NATIVE",
        active_tab: "ext:payment_links:payment_link",
        overview_content: [%{inner_block: fn _, _ -> "Overview" end}]
      )

    assert html =~ "Invoice Link"
    assert html =~ ~s(phx-click="payment_link_generate")
    assert html =~ ~s(id="invoice-payment-status")
    refute html =~ "extension_action"
  end

  test "existing payment link data renders and read-only users have no mutation controls", %{
    conn: conn,
    tenant: tenant,
    invoice: invoice
  } do
    {:ok, schema} =
      Schema.new(%{
        token: "retained-token",
        url: "https://example.com/pay/retained-token",
        status: "active",
        created_at: DateTime.utc_now()
      })

    assert {:ok, _} =
             PaymentLinks.put_payment_link(tenant.id, invoice.id, schema,
               actor: conn.assigns.actor
             )

    reader = Actor.for_api_client(tenant, scopes: ["finance:read"])
    Application.put_env(:backfill_core, :stripe_payment_collection_enabled, false)

    record_html =
      render_component(&RecordPage.record_page/1,
        tenant: tenant,
        actor: reader,
        record: invoice,
        resource_type: :invoice,
        display_id: "INV-RETAINED",
        active_tab: "ext:payment_links:payment_link",
        overview_content: [%{inner_block: fn _, _ -> "Overview" end}]
      )

    assert record_html =~ "Invoice Link"
    assert record_html =~ "https://example.com/pay/retained-token"

    html =
      render_component(&PaymentLinksComponents.payment_tab/1,
        tenant: tenant,
        actor: reader,
        record: invoice
      )

    assert html =~ "https://example.com/pay/retained-token"
    assert html =~ "Copy Link"
    refute html =~ "payment_link_cancel"
    refute html =~ "payment_link_send_email"

    socket = %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        flash: %{},
        actor: reader,
        tenant: tenant,
        selected_invoice: invoice,
        invoice_customer: %{email: "customer@example.com"}
      }
    }

    assert {:noreply, denied} = InvoiceLive.handle_event("payment_link_send_email", %{}, socket)
    assert denied.assigns.flash["error"] == "You do not have permission to send invoice emails."
    assert Oban.Testing.all_enqueued(repo: Backfill.Repo, worker: InvoiceEmailWorker) == []
  end
end
