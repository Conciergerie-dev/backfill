# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Extensions.PaymentLinksTest do
  use Backfill.DataCase, async: false

  alias Backfill.Extensions.PaymentLinks
  alias Backfill.Extensions.PaymentLinks.Schema

  import Backfill.TenantsFixtures

  setup do
    preserve_stripe_payment_config()

    tenant = tenant_fixture()
    Backfill.Repo.put_tenant(tenant.id)
    {:ok, tenant: tenant}
  end

  describe "auto_enabled?/1" do
    test "returns false when host-owned Stripe payment collection is not configured", %{
      tenant: tenant
    } do
      refute PaymentLinks.auto_enabled?(tenant.id)
    end

    test "returns false when payment collection is disabled", %{tenant: tenant} do
      configure_host_payment_collection(false)

      refute PaymentLinks.auto_enabled?(tenant.id)
    end

    test "returns true when payment collection is enabled (boolean)", %{tenant: tenant} do
      configure_host_payment_collection(true)

      assert PaymentLinks.auto_enabled?(tenant.id)
    end

    test "returns true when payment collection is enabled (string)", %{tenant: tenant} do
      configure_host_payment_collection("true")

      assert PaymentLinks.auto_enabled?(tenant.id)
    end
  end

  describe "can_generate_link?/2" do
    setup do
      configure_host_payment_collection(true)
      :ok
    end

    test "returns true for open invoice without existing link", %{tenant: tenant} do
      record = %{id: Ecto.UUID.generate(), approval_status: :approved, payment_status: :unpaid}
      assert PaymentLinks.can_generate_link?(record, tenant)
    end

    test "returns false for draft invoice", %{tenant: tenant} do
      record = %{id: Ecto.UUID.generate(), approval_status: :draft}
      refute PaymentLinks.can_generate_link?(record, tenant)
    end

    test "returns false for paid invoice", %{tenant: tenant} do
      record = %{id: Ecto.UUID.generate(), approval_status: :approved, payment_status: :paid}
      refute PaymentLinks.can_generate_link?(record, tenant)
    end

    test "returns false when active payment link already exists", %{tenant: tenant} do
      invoice_id = Ecto.UUID.generate()
      record = %{id: invoice_id, approval_status: :approved, payment_status: :unpaid}

      {:ok, schema} =
        Schema.new(%{
          token: "token_existing",
          url: "https://books.example.com/pay/token_existing",
          status: "active",
          created_at: DateTime.utc_now()
        })

      {:ok, _} = PaymentLinks.put_payment_link(tenant.id, invoice_id, schema)

      refute PaymentLinks.can_generate_link?(record, tenant)
    end

    test "returns true when existing link is not active (expired)", %{tenant: tenant} do
      invoice_id = Ecto.UUID.generate()
      record = %{id: invoice_id, approval_status: :approved, payment_status: :unpaid}

      {:ok, schema} =
        Schema.new(%{
          token: "token_expired",
          url: "https://books.example.com/pay/token_expired",
          status: "expired",
          created_at: DateTime.utc_now()
        })

      {:ok, _} = PaymentLinks.put_payment_link(tenant.id, invoice_id, schema)

      assert PaymentLinks.can_generate_link?(record, tenant)
    end
  end

  describe "can_generate_link?/2 stripe-sourced" do
    setup do
      configure_host_payment_collection(false)
      :ok
    end

    test "returns true for open Stripe invoice even without payment_collection", %{
      tenant: tenant
    } do
      record = %{
        id: Ecto.UUID.generate(),
        approval_status: :approved,
        payment_status: :unpaid,
        source_system: "stripe"
      }

      assert PaymentLinks.can_generate_link?(record, tenant)
    end

    test "returns false for non-Stripe invoice without payment_collection", %{tenant: tenant} do
      record = %{
        id: Ecto.UUID.generate(),
        approval_status: :approved,
        payment_status: :unpaid,
        source_system: "manual"
      }

      refute PaymentLinks.can_generate_link?(record, tenant)
    end
  end

  describe "has_active_link?/2" do
    test "returns false when no payment link exists", %{tenant: tenant} do
      record = %{id: Ecto.UUID.generate()}
      refute PaymentLinks.has_active_link?(record, tenant)
    end

    test "returns true when active link exists", %{tenant: tenant} do
      invoice_id = Ecto.UUID.generate()
      record = %{id: invoice_id}

      {:ok, schema} =
        Schema.new(%{
          token: "token_active",
          url: "https://books.example.com/pay/token_active",
          status: "active",
          created_at: DateTime.utc_now()
        })

      {:ok, _} = PaymentLinks.put_payment_link(tenant.id, invoice_id, schema)

      assert PaymentLinks.has_active_link?(record, tenant)
    end

    test "returns false when link exists but is not active", %{tenant: tenant} do
      invoice_id = Ecto.UUID.generate()
      record = %{id: invoice_id}

      {:ok, schema} =
        Schema.new(%{
          token: "token_paid",
          url: "https://books.example.com/pay/token_paid",
          status: "paid",
          created_at: DateTime.utc_now()
        })

      {:ok, _} = PaymentLinks.put_payment_link(tenant.id, invoice_id, schema)

      refute PaymentLinks.has_active_link?(record, tenant)
    end
  end

  describe "has_payment_link?/2" do
    test "returns false when no payment link exists", %{tenant: tenant} do
      record = %{id: Ecto.UUID.generate()}
      refute PaymentLinks.has_payment_link?(record, tenant)
    end

    test "returns true when any payment link exists regardless of status", %{tenant: tenant} do
      invoice_id = Ecto.UUID.generate()
      record = %{id: invoice_id}

      {:ok, schema} =
        Schema.new(%{
          token: "token_cancelled",
          url: "https://books.example.com/pay/token_cancelled",
          status: "cancelled",
          created_at: DateTime.utc_now()
        })

      {:ok, _} = PaymentLinks.put_payment_link(tenant.id, invoice_id, schema)

      assert PaymentLinks.has_payment_link?(record, tenant)
    end
  end

  describe "data store operations" do
    test "put and get payment link", %{tenant: tenant} do
      invoice_id = Ecto.UUID.generate()

      {:ok, schema} =
        Schema.new(%{
          token: "token_test",
          url: "https://books.example.com/pay/token_test",
          status: "active",
          created_at: DateTime.utc_now()
        })

      assert {:ok, _} = PaymentLinks.put_payment_link(tenant.id, invoice_id, schema)
      assert {:ok, retrieved} = PaymentLinks.get_payment_link(tenant.id, invoice_id)
      assert retrieved.token == "token_test"
      assert retrieved.url == "https://books.example.com/pay/token_test"
      assert retrieved.status == "active"
    end

    test "update payment link status", %{tenant: tenant} do
      invoice_id = Ecto.UUID.generate()

      {:ok, schema} =
        Schema.new(%{
          token: "token_update",
          url: "https://books.example.com/pay/token_update",
          status: "active",
          created_at: DateTime.utc_now()
        })

      {:ok, _} = PaymentLinks.put_payment_link(tenant.id, invoice_id, schema)

      {:ok, _} =
        PaymentLinks.update_status(tenant.id, invoice_id, "paid", %{
          "paid_at" => DateTime.to_iso8601(DateTime.utc_now())
        })

      {:ok, updated} = PaymentLinks.get_payment_link(tenant.id, invoice_id)
      assert updated.status == "paid"
    end

    test "delete payment link", %{tenant: tenant} do
      invoice_id = Ecto.UUID.generate()

      {:ok, schema} =
        Schema.new(%{
          token: "token_delete",
          url: "https://books.example.com/pay/token_delete",
          status: "active",
          created_at: DateTime.utc_now()
        })

      {:ok, _} = PaymentLinks.put_payment_link(tenant.id, invoice_id, schema)
      assert :ok = PaymentLinks.delete_payment_link(tenant.id, invoice_id)
      assert {:error, :not_found} = PaymentLinks.get_payment_link(tenant.id, invoice_id)
    end
  end

  describe "Schema link_type" do
    test "Schema.new succeeds with link_type stripe_hosted and no token" do
      assert {:ok, schema} =
               Schema.new(%{
                 url: "https://invoice.stripe.com/i/acct_123/test_456",
                 status: "active",
                 link_type: "stripe_hosted",
                 created_at: DateTime.utc_now()
               })

      assert schema.link_type == "stripe_hosted"
      assert schema.token == nil
      assert schema.url == "https://invoice.stripe.com/i/acct_123/test_456"
    end

    test "Schema.new fails with link_type backfill and no token" do
      assert {:error, {:missing_required_field, :token}} =
               Schema.new(%{
                 url: "https://books.example.com/pay/some_token",
                 status: "active",
                 link_type: "backfill",
                 created_at: DateTime.utc_now()
               })
    end

    test "Schema.new defaults link_type to backfill" do
      assert {:ok, schema} =
               Schema.new(%{
                 token: "test_token",
                 url: "https://books.example.com/pay/test_token",
                 status: "active",
                 created_at: DateTime.utc_now()
               })

      assert schema.link_type == "backfill"
    end

    test "Schema.stripe_hosted? returns true for stripe_hosted link" do
      {:ok, schema} =
        Schema.new(%{
          url: "https://invoice.stripe.com/i/acct_123/test_456",
          status: "active",
          link_type: "stripe_hosted",
          created_at: DateTime.utc_now()
        })

      assert Schema.stripe_hosted?(schema)
    end

    test "Schema.stripe_hosted? returns false for backfill link" do
      {:ok, schema} =
        Schema.new(%{
          token: "test_token",
          url: "https://books.example.com/pay/test_token",
          status: "active",
          link_type: "backfill",
          created_at: DateTime.utc_now()
        })

      refute Schema.stripe_hosted?(schema)
    end

    test "Schema.to_map includes link_type" do
      {:ok, schema} =
        Schema.new(%{
          url: "https://invoice.stripe.com/i/acct_123/test_456",
          status: "active",
          link_type: "stripe_hosted",
          created_at: DateTime.utc_now()
        })

      map = Schema.to_map(schema)
      assert map["link_type"] == "stripe_hosted"
    end

    test "round-trip: store and retrieve stripe_hosted link preserves link_type", %{
      tenant: tenant
    } do
      invoice_id = Ecto.UUID.generate()

      {:ok, schema} =
        Schema.new(%{
          url: "https://invoice.stripe.com/i/acct_123/test_456",
          status: "active",
          link_type: "stripe_hosted",
          created_at: DateTime.utc_now()
        })

      {:ok, _} = PaymentLinks.put_payment_link(tenant.id, invoice_id, schema)
      {:ok, retrieved} = PaymentLinks.get_payment_link(tenant.id, invoice_id)

      assert retrieved.link_type == "stripe_hosted"
      assert retrieved.token == nil
      assert retrieved.url == "https://invoice.stripe.com/i/acct_123/test_456"
    end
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
