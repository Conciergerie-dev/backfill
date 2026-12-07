# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Extensions.PaymentLinks.ServiceTest do
  use Backfill.DataCase, async: false

  alias Backfill.Actor
  alias Backfill.Domains.Platform
  alias Backfill.Extensions.PaymentLinks.Service
  alias Backfill.Extensions.PaymentLinks.Schema
  alias Backfill.Extensions.PaymentLinks

  import Backfill.TenantsFixtures

  setup do
    preserve_stripe_payment_config()

    tenant = tenant_fixture()
    Backfill.Repo.put_tenant(tenant.id)
    {:ok, tenant: tenant}
  end

  describe "generate_payment_link/2 validation" do
    setup do
      configure_host_payment_collection(true)
      :ok
    end

    test "rejects invoice with zero amount", %{tenant: tenant} do
      invoice = build_invoice(tenant, total_amount: Decimal.new("0"))

      assert {:error, :invoice_amount_must_be_positive} =
               Service.generate_payment_link(invoice, tenant)
    end

    test "rejects invoice with nil amount", %{tenant: tenant} do
      invoice = build_invoice(tenant, total_amount: nil)

      assert {:error, :invoice_missing_amount} =
               Service.generate_payment_link(invoice, tenant)
    end

    test "rejects invoice with negative amount", %{tenant: tenant} do
      invoice = build_invoice(tenant, total_amount: Decimal.new("-50"))

      assert {:error, :invoice_amount_must_be_positive} =
               Service.generate_payment_link(invoice, tenant)
    end
  end

  describe "generate_payment_link/2 without payment collection" do
    setup do
      configure_host_payment_collection(false)
      :ok
    end

    test "rejects when payment collection not enabled", %{tenant: tenant} do
      invoice = build_invoice(tenant, total_amount: Decimal.new("100"))

      assert {:error, :payment_collection_not_enabled} =
               Service.generate_payment_link(invoice, tenant)
    end
  end

  describe "cancel_payment_link/2" do
    test "returns error for non-existent payment link", %{tenant: tenant} do
      non_existent_id = Ecto.UUID.generate()
      assert {:error, :not_found} = Service.cancel_payment_link(non_existent_id, tenant)
    end

    test "returns error when trying to cancel paid link", %{tenant: tenant} do
      invoice_id = Ecto.UUID.generate()

      {:ok, schema} =
        Schema.new(%{
          token: "token_paid",
          url: "https://books.example.com/pay/token_paid",
          status: "paid",
          created_at: DateTime.utc_now()
        })

      {:ok, _} = PaymentLinks.put_payment_link(tenant.id, invoice_id, schema)

      assert {:error, :cannot_cancel_paid_link} = Service.cancel_payment_link(invoice_id, tenant)
    end

    test "returns error when trying to cancel already cancelled link", %{tenant: tenant} do
      invoice_id = Ecto.UUID.generate()

      {:ok, schema} =
        Schema.new(%{
          token: "token_cancelled",
          url: "https://books.example.com/pay/token_cancelled",
          status: "cancelled",
          created_at: DateTime.utc_now()
        })

      {:ok, _} = PaymentLinks.put_payment_link(tenant.id, invoice_id, schema)

      assert {:error, :already_cancelled} = Service.cancel_payment_link(invoice_id, tenant)
    end

    test "returns error when trying to cancel expired link", %{tenant: tenant} do
      invoice_id = Ecto.UUID.generate()

      {:ok, schema} =
        Schema.new(%{
          token: "token_expired",
          url: "https://books.example.com/pay/token_expired",
          status: "expired",
          created_at: DateTime.utc_now()
        })

      {:ok, _} = PaymentLinks.put_payment_link(tenant.id, invoice_id, schema)

      assert {:error, :already_expired} = Service.cancel_payment_link(invoice_id, tenant)
    end
  end

  describe "generate_payment_link/2 stripe-sourced invoices" do
    setup do
      configure_host_payment_collection(false)
      :ok
    end

    test "generates stripe_hosted link for Stripe invoice with hosted_invoice_url", %{
      tenant: tenant
    } do
      invoice =
        build_invoice(tenant,
          total_amount: Decimal.new("100"),
          source_system: "stripe",
          metadata: %{"hosted_invoice_url" => "https://invoice.stripe.com/i/acct_123/test_456"}
        )

      assert {:ok, schema} = Service.generate_payment_link(invoice, tenant)
      assert schema.link_type == "stripe_hosted"
      assert schema.url == "https://invoice.stripe.com/i/acct_123/test_456"
      assert schema.token == nil
      assert schema.expires_at == nil
      assert schema.status == "active"
    end

    test "falls back to backfill hosted for Stripe invoice without hosted_invoice_url", %{
      tenant: tenant
    } do
      invoice =
        build_invoice(tenant,
          total_amount: Decimal.new("100"),
          source_system: "stripe",
          metadata: %{}
        )

      # Falls back to backfill flow, which requires payment_collection_enabled
      assert {:error, :payment_collection_not_enabled} =
               Service.generate_payment_link(invoice, tenant)
    end

    test "falls back to backfill hosted for Stripe invoice with empty hosted_invoice_url", %{
      tenant: tenant
    } do
      invoice =
        build_invoice(tenant,
          total_amount: Decimal.new("100"),
          source_system: "stripe",
          metadata: %{"hosted_invoice_url" => ""}
        )

      assert {:error, :payment_collection_not_enabled} =
               Service.generate_payment_link(invoice, tenant)
    end
  end

  describe "cancel_payment_link/2 stripe_hosted" do
    test "rejects cancellation of stripe_hosted link", %{tenant: tenant} do
      invoice_id = Ecto.UUID.generate()

      {:ok, schema} =
        Schema.new(%{
          url: "https://invoice.stripe.com/i/acct_123/test_456",
          status: "active",
          link_type: "stripe_hosted",
          created_at: DateTime.utc_now()
        })

      {:ok, _} = PaymentLinks.put_payment_link(tenant.id, invoice_id, schema)

      assert {:error, :cannot_cancel_stripe_hosted} =
               Service.cancel_payment_link(invoice_id, tenant)
    end
  end

  describe "create_checkout_session/3" do
    test "returns error when tenant is not loaded on invoice", %{tenant: tenant} do
      invoice = build_invoice(tenant, total_amount: Decimal.new("100"))

      assert {:error, :tenant_not_loaded} =
               Service.create_checkout_session(invoice, tenant.id, "test_token")
    end

    test "returns error when no Stripe connection exists", %{tenant: tenant} do
      # No stripe connection setup in this describe block
      invoice = build_invoice_with_tenant(tenant, total_amount: Decimal.new("100"))

      assert {:error, :stripe_not_configured} =
               Service.create_checkout_session(invoice, tenant.id, "test_token")
    end
  end

  describe "actor authorization" do
    test "generating and cancelling a native link honors the acting user's permissions", %{
      tenant: tenant
    } do
      reader = Actor.for_api_client(tenant, scopes: ["finance:read"])
      writer = Actor.for_api_client(tenant, scopes: ["finance:read", "finance:write"])

      invoice =
        build_invoice(tenant,
          source_system: "stripe",
          metadata: %{"hosted_invoice_url" => "https://invoice.stripe.com/native-link"}
        )

      assert {:error, %Ash.Error.Forbidden{}} =
               Service.generate_payment_link(invoice, tenant, actor: reader)

      assert {:error, :not_found} = PaymentLinks.get_payment_link(tenant.id, invoice.id)
      assert {:ok, stripe_link} = Service.generate_payment_link(invoice, tenant, actor: writer)

      assert {:ok, _} =
               PaymentLinks.put_payment_link(
                 tenant.id,
                 invoice.id,
                 %{stripe_link | link_type: "backfill", token: "native-token"},
                 actor: writer
               )

      [original] =
        Platform.get_extension_data_for_resource!(
          "payment_links",
          "invoice",
          invoice.id,
          tenant: tenant.id,
          actor: reader
        )

      assert {:error, %Ash.Error.Forbidden{}} =
               Service.cancel_payment_link(invoice.id, tenant, actor: reader)

      assert {:ok, %Schema{status: "active"}} =
               PaymentLinks.get_payment_link(tenant.id, invoice.id, actor: reader)

      assert {:ok, :cancelled} = Service.cancel_payment_link(invoice.id, tenant, actor: writer)

      [cancelled] =
        Platform.get_extension_data_for_resource!(
          "payment_links",
          "invoice",
          invoice.id,
          tenant: tenant.id,
          actor: reader
        )

      assert cancelled.id == original.id
      assert cancelled.data["status"] == "cancelled"
    end
  end

  # Helper to build a fake invoice struct (no tenant loaded)
  defp build_invoice(tenant, attrs) do
    %{
      id: Keyword.get(attrs, :id, Ecto.UUID.generate()),
      tenant_id: tenant.id,
      tenant: %Ecto.Association.NotLoaded{__field__: :tenant, __owner__: :fake},
      total_amount: Keyword.get(attrs, :total_amount, Decimal.new("100.00")),
      currency: Keyword.get(attrs, :currency, "USD"),
      document_number: Keyword.get(attrs, :document_number, "INV-001"),
      approval_status: Keyword.get(attrs, :approval_status, :approved),
      payment_status: Keyword.get(attrs, :payment_status, :unpaid),
      source_system: Keyword.get(attrs, :source_system, "manual"),
      metadata: Keyword.get(attrs, :metadata, %{})
    }
  end

  # Helper to build a fake invoice struct with tenant loaded
  defp build_invoice_with_tenant(tenant, attrs) do
    %{
      id: Keyword.get(attrs, :id, Ecto.UUID.generate()),
      tenant_id: tenant.id,
      tenant: tenant,
      total_amount: Keyword.get(attrs, :total_amount, Decimal.new("100.00")),
      currency: Keyword.get(attrs, :currency, "USD"),
      document_number: Keyword.get(attrs, :document_number, "INV-001"),
      document_lines: [],
      customer: nil,
      approval_status: Keyword.get(attrs, :approval_status, :approved),
      payment_status: Keyword.get(attrs, :payment_status, :unpaid)
    }
  end

  defp configure_host_payment_collection(enabled) do
    Application.put_env(:backfill_core, :stripe_api_key, "sk_test_fake_key")
    Application.put_env(:backfill_core, :stripe_payment_collection_enabled, enabled)
  end

  defp preserve_stripe_payment_config do
    keys = [:stripe_api_key, :stripe_payment_collection_enabled, :stripe_payment_link_expiry_days]
    original = Map.new(keys, &{&1, Application.get_env(:backfill_core, &1)})

    Enum.each(keys, &Application.delete_env(:backfill_core, &1))

    on_exit(fn ->
      Enum.each(original, fn
        {key, nil} -> Application.delete_env(:backfill_core, key)
        {key, value} -> Application.put_env(:backfill_core, key, value)
      end)
    end)
  end
end
