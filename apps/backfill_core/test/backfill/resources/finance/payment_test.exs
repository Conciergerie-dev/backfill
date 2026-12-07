# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.PaymentTest do
  @moduledoc """
  Unit tests for Payment resource CRUD, ingest/upsert, and field storage.
  """
  use Backfill.DataCase, async: true

  alias Backfill.Domains.Finance
  alias Backfill.TenantsFixtures

  import Backfill.FinanceFixtures

  setup do
    tenant = TenantsFixtures.tenant_fixture()
    %{tenant: tenant}
  end

  defp create_payment!(tenant, overrides \\ %{}) do
    defaults = %{
      "source_system" => "test",
      "source_id" => "pay-#{System.unique_integer([:positive])}",
      "amount" => "100.00",
      "currency" => "USD",
      "status" => "completed",
      "payment_method" => "card"
    }

    canonical = Map.merge(defaults, overrides)

    {:ok, payment} =
      create_canonical_payment(
        %{tenant_id: tenant.id, canonical: canonical},
        tenant: tenant.id
      )

    payment
  end

  describe "create_canonical_payment/2 (ingest)" do
    test "creates payment with required attributes", %{tenant: tenant} do
      {:ok, payment} =
        create_canonical_payment(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "stripe",
              "source_id" => "pi_abc123",
              "amount" => "250.00",
              "currency" => "USD",
              "status" => "completed",
              "payment_method" => "card"
            }
          },
          tenant: tenant.id
        )

      assert payment.source_system == "stripe"
      assert payment.source_id == "pi_abc123"
      assert Decimal.equal?(payment.amount, Decimal.new("250.00"))
      assert payment.currency == "USD"
      assert payment.status == :completed
      assert payment.payment_method == "card"
      assert payment.payment_method_type == "credit_card"
    end

    test "stores customer_id and invoice_id", %{tenant: tenant} do
      # Create customer so resolver can find it by source_id
      {:ok, customer} =
        Backfill.Domains.Finance.create_canonical_customer(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "test",
              "source_id" => "cus_12345",
              "name" => "Test Customer"
            }
          },
          tenant: tenant.id
        )

      payment =
        create_payment!(tenant, %{
          "customer_id" => "cus_12345",
          "invoice_id" => "inv_67890"
        })

      assert payment.customer_id == customer.id
      assert payment.invoice_id == "inv_67890"
    end

    test "stores fee and tax fields", %{tenant: tenant} do
      payment =
        create_payment!(tenant, %{
          "amount" => "1000.00",
          "fee_amount" => "29.30",
          "net_amount" => "970.70",
          "tax_amount" => "5.00",
          "balance_transaction_id" => "txn_abc",
          "fee_details" => [%{"amount" => 2930, "currency" => "usd", "type" => "stripe_fee"}]
        })

      assert Decimal.equal?(payment.fee_amount, Decimal.new("29.30"))
      assert Decimal.equal?(payment.net_amount, Decimal.new("970.70"))
      assert Decimal.equal?(payment.tax_amount, Decimal.new("5.00"))
      assert payment.balance_transaction_id == "txn_abc"
      assert length(payment.fee_details) == 1
      assert hd(payment.fee_details)["type"] == "stripe_fee"
    end

    test "stores multicurrency fields", %{tenant: tenant} do
      payment =
        create_payment!(tenant, %{
          "source_currency" => "EUR",
          "settlement_currency" => "USD",
          "exchange_rate" => "1.08"
        })

      assert payment.source_currency == "EUR"
      assert payment.settlement_currency == "USD"
      assert Decimal.equal?(payment.exchange_rate, Decimal.new("1.08"))
    end

    test "stores payment_method_details", %{tenant: tenant} do
      details = %{"type" => "card", "brand" => "visa", "last4" => "4242", "funding" => "credit"}

      payment = create_payment!(tenant, %{"payment_method_details" => details})

      assert payment.payment_method_type == "credit_card"
      assert payment.payment_method_details["brand"] == "visa"
      assert payment.payment_method_details["last4"] == "4242"
    end

    test "stores source_metadata", %{tenant: tenant} do
      payment =
        create_payment!(tenant, %{
          "source_metadata" => %{"stripe_charge_id" => "ch_abc"}
        })

      assert payment.source_metadata["stripe_charge_id"] == "ch_abc"
    end

    test "stores metadata", %{tenant: tenant} do
      payment =
        create_payment!(tenant, %{
          "metadata" => %{"allocations" => %{"inv-1" => "100.00"}}
        })

      assert payment.metadata["allocations"]["inv-1"] == "100.00"
    end

    test "defaults source_system to api", %{tenant: tenant} do
      {:ok, payment} =
        create_canonical_payment(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_id" => "pay-no-system",
              "amount" => "50.00",
              "currency" => "USD",
              "status" => "completed"
            }
          },
          tenant: tenant.id
        )

      assert payment.source_system == "api"
    end

    test "resolves source_id from payment_id fallback", %{tenant: tenant} do
      {:ok, payment} =
        create_canonical_payment(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "test",
              "payment_id" => "fallback-pid",
              "amount" => "50.00",
              "currency" => "USD",
              "status" => "completed"
            }
          },
          tenant: tenant.id
        )

      assert payment.source_id == "fallback-pid"
    end

    test "resolves amount from total_amount fallback", %{tenant: tenant} do
      {:ok, payment} =
        create_canonical_payment(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "test",
              "source_id" => "pay-total-amt",
              "total_amount" => "75.00",
              "currency" => "USD",
              "status" => "completed"
            }
          },
          tenant: tenant.id
        )

      assert Decimal.equal?(payment.amount, Decimal.new("75.00"))
    end
  end

  describe "upsert behavior" do
    test "upserts on source_identity", %{tenant: tenant} do
      connection = create_connection!(tenant)

      canonical = %{
        "connection_id" => connection.id,
        "source_system" => "stripe",
        "source_id" => "pi_upsert1",
        "amount" => "100.00",
        "currency" => "USD",
        "status" => "completed"
      }

      {:ok, first} =
        create_canonical_payment(
          %{tenant_id: tenant.id, canonical: canonical},
          tenant: tenant.id
        )

      updated = Map.merge(canonical, %{"amount" => "200.00", "status" => "refunded"})

      {:ok, second} =
        create_canonical_payment(
          %{tenant_id: tenant.id, canonical: updated},
          tenant: tenant.id
        )

      assert first.id == second.id
      assert Decimal.equal?(second.amount, Decimal.new("200.00"))
      assert second.status == :refunded
    end

    test "different source_ids create separate payments", %{tenant: tenant} do
      p1 = create_payment!(tenant, %{"source_id" => "pay-a"})
      p2 = create_payment!(tenant, %{"source_id" => "pay-b"})
      assert p1.id != p2.id
    end
  end

  describe "get_canonical_payment/2" do
    test "retrieves payment by ID", %{tenant: tenant} do
      payment = create_payment!(tenant)
      {:ok, found} = Finance.get_canonical_payment(payment.id, tenant: tenant.id)
      assert found.id == payment.id
    end

    test "returns error for non-existent ID", %{tenant: tenant} do
      assert {:error, _} =
               Finance.get_canonical_payment(Ash.UUID.generate(), tenant: tenant.id)
    end
  end

  describe "list_canonical_payments/1" do
    test "returns all payments for tenant", %{tenant: tenant} do
      p1 = create_payment!(tenant, %{"source_id" => "list-p1"})
      p2 = create_payment!(tenant, %{"source_id" => "list-p2"})

      {:ok, payments} = Finance.list_canonical_payments(tenant: tenant.id)
      ids = Enum.map(payments, & &1.id)

      assert p1.id in ids
      assert p2.id in ids
    end
  end

  describe "update" do
    test "updates accepted fields", %{tenant: tenant} do
      payment = create_payment!(tenant)

      {:ok, updated} =
        payment
        |> Ash.Changeset.for_update(:update, %{
          payment_method: "ach",
          invoice_id: "inv-linked"
        })
        |> Ash.update(tenant: tenant.id)

      assert updated.payment_method == "ach"
      assert updated.invoice_id == "inv-linked"
    end
  end

  defp create_connection!(tenant) do
    {:ok, connection} =
      Backfill.Resources.TenantConnection
      |> Ash.Changeset.for_create(:create, %{
        connector: "test",
        connection_id: "conn-#{System.unique_integer([:positive])}",
        label: "Test Connection"
      })
      |> Ash.create(tenant: tenant.id)

    connection
  end

  describe "tenant isolation" do
    test "payments from one tenant are not visible to another", %{tenant: tenant} do
      create_payment!(tenant, %{"source_id" => "iso-pay"})

      tenant2 = TenantsFixtures.tenant_fixture()
      {:ok, t2_payments} = Finance.list_canonical_payments(tenant: tenant2.id)

      refute Enum.any?(t2_payments, &(&1.source_id == "iso-pay"))
    end
  end
end
