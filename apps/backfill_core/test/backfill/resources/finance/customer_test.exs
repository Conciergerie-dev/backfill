# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.CustomerTest do
  @moduledoc """
  Unit tests for Customer resource CRUD, query actions, and upsert behavior.
  Policy tests are in customer_policy_test.exs.
  """
  use Backfill.DataCase, async: true

  alias Backfill.Domains.Finance
  alias Backfill.TenantsFixtures

  setup do
    tenant = TenantsFixtures.tenant_fixture()
    %{tenant: tenant}
  end

  defp create_customer!(tenant, overrides \\ %{}) do
    defaults = %{
      "source_system" => "test",
      "source_id" => "cust-#{System.unique_integer([:positive])}",
      "name" => "Test Customer"
    }

    canonical = Map.merge(defaults, overrides)

    {:ok, customer} =
      Finance.create_canonical_customer(
        %{tenant_id: tenant.id, canonical: canonical},
        tenant: tenant.id
      )

    customer
  end

  describe "create_canonical_customer/2 (ingest)" do
    test "creates customer with required attributes", %{tenant: tenant} do
      {:ok, customer} =
        Finance.create_canonical_customer(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "quickbooks",
              "source_id" => "qb-cust-001",
              "name" => "Acme Corp",
              "email" => "billing@acme.com",
              "phone" => "555-1234",
              "currency" => "USD"
            }
          },
          tenant: tenant.id
        )

      assert customer.source_system == "quickbooks"
      assert customer.source_id == "qb-cust-001"
      assert customer.name == "Acme Corp"
      assert customer.email == "billing@acme.com"
      assert customer.phone == "555-1234"
      assert customer.currency == "USD"
    end

    test "requires name", %{tenant: tenant} do
      assert {:error, _} =
               Finance.create_canonical_customer(
                 %{
                   tenant_id: tenant.id,
                   canonical: %{
                     "source_system" => "test",
                     "source_id" => "cust-no-name"
                   }
                 },
                 tenant: tenant.id
               )
    end

    test "mirrors address into finance_addresses as the default billing row", %{tenant: tenant} do
      address = %{"line1" => "123 Main St", "city" => "Boston", "state" => "MA"}

      customer =
        create_customer!(tenant, %{
          "name" => "Address Customer",
          "address" => address
        })

      {:ok, [billing]} =
        Finance.get_default_billing_address("customer", customer.id, tenant: tenant.id)

      assert billing.city == "Boston"
      assert billing.line1 == "123 Main St"
      assert billing.state == "MA"
      assert billing.is_default_billing == true
    end

    test "stores tax_ids as array of maps", %{tenant: tenant} do
      customer =
        create_customer!(tenant, %{
          "name" => "Tax Customer",
          "tax_ids" => [%{"type" => "EIN", "value" => "12-3456789"}]
        })

      assert length(customer.tax_ids) == 1
      assert hd(customer.tax_ids)["type"] == "EIN"
    end

    test "stores structured tax exemption fields from canonical payload", %{tenant: tenant} do
      customer =
        create_customer!(tenant, %{
          "name" => "Tax Exempt Customer",
          "tax_exempt_status" => "reverse_charge",
          "tax_exempt_reason" => "EU reverse charge",
          "tax_exemption_certificate" => %{
            "number" => "EU-VAT-123",
            "issuing_authority" => "EU",
            "expires_on" => "2027-12-31"
          }
        })

      assert customer.tax_exempt_status == :reverse_charge
      assert customer.tax_exempt_reason == "EU reverse charge"
      assert customer.tax_exemption_certificate["number"] == "EU-VAT-123"
    end

    test "backfills legacy tax_exempt reason into structured fields", %{tenant: tenant} do
      customer =
        create_customer!(tenant, %{
          "name" => "Legacy Exempt Customer",
          "tax_exempt" => "Resale certificate"
        })

      assert customer.tax_exempt_status == :exempt
      assert customer.tax_exempt_reason == "Resale certificate"
      assert customer.tax_exemption_certificate == %{}
    end

    test "stores metadata", %{tenant: tenant} do
      customer =
        create_customer!(tenant, %{
          "name" => "Meta Customer",
          "metadata" => %{"tier" => "enterprise"}
        })

      assert customer.metadata["tier"] == "enterprise"
    end

    test "stores customer foundation fields", %{tenant: tenant} do
      customer =
        create_customer!(tenant, %{
          "name" => "Foundation Customer",
          "credit_limit" => "50000.00",
          "sales_rep_id" => "rep_west",
          "price_level_id" => "enterprise",
          "category_ids" => ["strategic", "west"]
        })

      assert Decimal.equal?(customer.credit_limit, Decimal.new("50000.00"))
      assert customer.sales_rep_id == "rep_west"
      assert customer.price_level_id == "enterprise"
      assert customer.category_ids == ["strategic", "west"]
    end

    test "creates no finance_addresses rows when no address is supplied", %{tenant: tenant} do
      customer = create_customer!(tenant)

      {:ok, addresses} =
        Finance.list_addresses_for_entity("customer", customer.id, tenant: tenant.id)

      assert addresses == []
    end

    test "defaults tax_ids to empty list", %{tenant: tenant} do
      customer = create_customer!(tenant)
      assert customer.tax_ids == []
    end
  end

  describe "upsert behavior" do
    test "upserts on source_identity", %{tenant: tenant} do
      connection = create_connection!(tenant)

      canonical = %{
        "connection_id" => connection.id,
        "source_system" => "stripe",
        "source_id" => "cus_upsert1",
        "name" => "Original Name"
      }

      {:ok, first} =
        Finance.create_canonical_customer(
          %{tenant_id: tenant.id, canonical: canonical},
          tenant: tenant.id
        )

      updated = Map.put(canonical, "name", "Updated Name")

      {:ok, second} =
        Finance.create_canonical_customer(
          %{tenant_id: tenant.id, canonical: updated},
          tenant: tenant.id
        )

      assert first.id == second.id
      assert second.name == "Updated Name"
    end

    test "different source_ids create separate customers", %{tenant: tenant} do
      c1 = create_customer!(tenant, %{"source_id" => "cust-a", "name" => "Customer A"})
      c2 = create_customer!(tenant, %{"source_id" => "cust-b", "name" => "Customer B"})

      assert c1.id != c2.id
    end

    test "different source_systems create separate customers", %{tenant: tenant} do
      c1 =
        create_customer!(tenant, %{
          "source_system" => "quickbooks",
          "source_id" => "same-id",
          "name" => "QB Customer"
        })

      c2 =
        create_customer!(tenant, %{
          "source_system" => "stripe",
          "source_id" => "same-id",
          "name" => "Stripe Customer"
        })

      assert c1.id != c2.id
    end
  end

  describe "get_canonical_customer/2" do
    test "retrieves customer by ID", %{tenant: tenant} do
      customer = create_customer!(tenant, %{"name" => "Get Me"})
      {:ok, found} = Finance.get_canonical_customer(customer.id, tenant: tenant.id)
      assert found.id == customer.id
      assert found.name == "Get Me"
    end

    test "returns error for non-existent ID", %{tenant: tenant} do
      assert {:error, _} =
               Finance.get_canonical_customer(Ash.UUID.generate(), tenant: tenant.id)
    end
  end

  describe "list_canonical_customers/1" do
    test "returns all customers for tenant", %{tenant: tenant} do
      c1 = create_customer!(tenant, %{"source_id" => "list-c1", "name" => "Cust 1"})
      c2 = create_customer!(tenant, %{"source_id" => "list-c2", "name" => "Cust 2"})

      {:ok, customers} = Finance.list_canonical_customers(tenant: tenant.id)
      ids = Enum.map(customers, & &1.id)

      assert c1.id in ids
      assert c2.id in ids
    end
  end

  describe "list_customers_by_source/2" do
    test "filters by source_system", %{tenant: tenant} do
      create_customer!(tenant, %{
        "source_system" => "quickbooks",
        "source_id" => "qb-filter-1",
        "name" => "QB Cust"
      })

      create_customer!(tenant, %{
        "source_system" => "stripe",
        "source_id" => "stripe-filter-1",
        "name" => "Stripe Cust"
      })

      {:ok, qb_customers} = Finance.list_customers_by_source("quickbooks", tenant: tenant.id)

      assert Enum.all?(qb_customers, &(&1.source_system == "quickbooks"))
      assert Enum.any?(qb_customers, &(&1.name == "QB Cust"))
    end
  end

  describe "find_customer_by_email/2" do
    test "finds customer by email", %{tenant: tenant} do
      customer =
        create_customer!(tenant, %{
          "name" => "Email Customer",
          "email" => "found@example.com"
        })

      {:ok, results} = Finance.find_customer_by_email("found@example.com", tenant: tenant.id)

      assert Enum.any?(results, &(&1.id == customer.id))
    end

    test "returns empty for unmatched email", %{tenant: tenant} do
      {:ok, results} = Finance.find_customer_by_email("nobody@example.com", tenant: tenant.id)
      assert results == []
    end
  end

  describe "search_customers/2" do
    test "searches by name substring", %{tenant: tenant} do
      create_customer!(tenant, %{"name" => "Acme Corporation", "source_id" => "search-name"})

      {:ok, results} = Finance.search_customers("Acme", tenant: tenant.id)

      assert Enum.any?(results, &(&1.name == "Acme Corporation"))
    end

    test "searches by email substring", %{tenant: tenant} do
      create_customer!(tenant, %{
        "name" => "Search Email Cust",
        "email" => "searchme@example.com",
        "source_id" => "search-email"
      })

      {:ok, results} = Finance.search_customers("searchme", tenant: tenant.id)

      assert Enum.any?(results, &(&1.email == "searchme@example.com"))
    end
  end

  describe "update" do
    test "updates accepted fields", %{tenant: tenant} do
      customer = create_customer!(tenant, %{"name" => "Before Update"})

      {:ok, updated} =
        customer
        |> Ash.Changeset.for_update(:update, %{
          name: "After Update",
          email: "new@example.com",
          company_name: "New Corp"
        })
        |> Ash.update(tenant: tenant.id)

      assert updated.name == "After Update"
      assert updated.email == "new@example.com"
      assert updated.company_name == "New Corp"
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
    test "customers from one tenant are not visible to another", %{tenant: tenant} do
      create_customer!(tenant, %{"source_id" => "iso-cust", "name" => "Tenant1 Only"})

      tenant2 = TenantsFixtures.tenant_fixture()
      {:ok, t2_customers} = Finance.list_canonical_customers(tenant: tenant2.id)

      refute Enum.any?(t2_customers, &(&1.name == "Tenant1 Only"))
    end
  end
end
