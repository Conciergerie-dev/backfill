# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.AddressTest do
  @moduledoc """
  Unit tests for Address resource CRUD, for_entity filtering,
  default uniqueness enforcement, and upsert behavior.
  """
  use Backfill.DataCase, async: true

  alias Backfill.Domains.Finance
  alias Backfill.TenantsFixtures

  import Backfill.FinanceFixtures

  setup do
    tenant = TenantsFixtures.tenant_fixture()

    customer =
      create_customer!(tenant, %{
        "source_system" => "test",
        "source_id" => "cust-addr-#{System.unique_integer([:positive])}",
        "name" => "Address Test Customer"
      })

    %{tenant: tenant, customer: customer}
  end

  defp create_customer!(tenant, overrides) do
    canonical =
      Map.merge(%{"source_system" => "test", "source_id" => "cust-x", "name" => "X"}, overrides)

    {:ok, customer} =
      Finance.create_canonical_customer(
        %{tenant_id: tenant.id, canonical: canonical},
        tenant: tenant.id
      )

    customer
  end

  defp create_address!(tenant, attrs) do
    {:ok, address} =
      Finance.create_address(
        Map.merge(%{tenant_id: tenant.id}, attrs),
        authorize?: false,
        tenant: tenant.id
      )

    address
  end

  describe "create_address/2" do
    test "creates address with all fields", %{tenant: tenant, customer: customer} do
      {:ok, address} =
        Finance.create_address(
          %{
            tenant_id: tenant.id,
            addressable_type: "customer",
            addressable_id: customer.id,
            label: "Main Office",
            address_type: "billing",
            is_default_billing: true,
            line1: "123 Main St",
            line2: "Suite 100",
            city: "Boston",
            state: "MA",
            postal_code: "02101",
            country: "US",
            country_code: "US",
            source_system: "test",
            source_id: "addr-1"
          },
          authorize?: false,
          tenant: tenant.id
        )

      assert address.addressable_type == "customer"
      assert address.addressable_id == customer.id
      assert address.label == "Main Office"
      assert address.line1 == "123 Main St"
      assert address.city == "Boston"
      assert address.state == "MA"
      assert address.country_code == "US"
      assert address.is_default_billing == true
      assert address.is_default_shipping == false
    end
  end

  describe "upsert_address/2" do
    test "creates on first call, updates on second", %{tenant: tenant, customer: customer} do
      attrs = %{
        tenant_id: tenant.id,
        addressable_type: "customer",
        addressable_id: customer.id,
        address_type: "billing",
        line1: "Original St",
        city: "Boston",
        state: "MA",
        source_system: "stripe",
        source_id: "addr-upsert-1"
      }

      {:ok, first} = Finance.upsert_address(attrs, authorize?: false, tenant: tenant.id)
      assert first.line1 == "Original St"

      {:ok, second} =
        Finance.upsert_address(
          Map.put(attrs, :line1, "Updated St"),
          authorize?: false,
          tenant: tenant.id
        )

      assert first.id == second.id
      assert second.line1 == "Updated St"
    end
  end

  describe "list_addresses_for_entity/3" do
    test "returns only addresses for the given entity", %{tenant: tenant, customer: customer} do
      create_address!(tenant, %{
        addressable_type: "customer",
        addressable_id: customer.id,
        address_type: "billing",
        line1: "Billing St",
        source_system: "test",
        source_id: "for-entity-1"
      })

      other_customer =
        create_customer!(tenant, %{
          "source_id" => "cust-other-#{System.unique_integer([:positive])}",
          "name" => "Other"
        })

      create_address!(tenant, %{
        addressable_type: "customer",
        addressable_id: other_customer.id,
        address_type: "billing",
        line1: "Other St",
        source_system: "test",
        source_id: "for-entity-2"
      })

      {:ok, addresses} =
        Finance.list_addresses_for_entity("customer", customer.id,
          authorize?: false,
          tenant: tenant.id
        )

      assert length(addresses) >= 1
      assert Enum.all?(addresses, &(&1.addressable_id == customer.id))
    end
  end

  describe "default billing uniqueness" do
    test "setting a new default billing clears the old one", %{tenant: tenant, customer: customer} do
      addr1 =
        create_address!(tenant, %{
          addressable_type: "customer",
          addressable_id: customer.id,
          address_type: "billing",
          is_default_billing: true,
          line1: "First Billing",
          source_system: "test",
          source_id: "default-b1"
        })

      _addr2 =
        create_address!(tenant, %{
          addressable_type: "customer",
          addressable_id: customer.id,
          address_type: "billing",
          is_default_billing: true,
          line1: "Second Billing",
          source_system: "test",
          source_id: "default-b2"
        })

      # Reload addr1 — should no longer be default
      {:ok, reloaded} = Finance.get_address(addr1.id, authorize?: false, tenant: tenant.id)
      assert reloaded.is_default_billing == false
    end
  end

  describe "default shipping uniqueness" do
    test "setting a new default shipping clears the old one", %{
      tenant: tenant,
      customer: customer
    } do
      addr1 =
        create_address!(tenant, %{
          addressable_type: "customer",
          addressable_id: customer.id,
          address_type: "shipping",
          is_default_shipping: true,
          line1: "First Shipping",
          source_system: "test",
          source_id: "default-s1"
        })

      _addr2 =
        create_address!(tenant, %{
          addressable_type: "customer",
          addressable_id: customer.id,
          address_type: "shipping",
          is_default_shipping: true,
          line1: "Second Shipping",
          source_system: "test",
          source_id: "default-s2"
        })

      {:ok, reloaded} = Finance.get_address(addr1.id, authorize?: false, tenant: tenant.id)
      assert reloaded.is_default_shipping == false
    end
  end

  describe "get_default_billing_address/3" do
    test "returns the default billing address", %{tenant: tenant, customer: customer} do
      create_address!(tenant, %{
        addressable_type: "customer",
        addressable_id: customer.id,
        address_type: "billing",
        is_default_billing: true,
        line1: "Default Billing",
        city: "NYC",
        state: "NY",
        source_system: "test",
        source_id: "get-default-b"
      })

      {:ok, [address]} =
        Finance.get_default_billing_address("customer", customer.id,
          authorize?: false,
          tenant: tenant.id
        )

      assert address.line1 == "Default Billing"
      assert address.is_default_billing == true
    end
  end

  describe "to_snapshot/1" do
    test "converts address to snapshot map" do
      address = %Backfill.Resources.Finance.Address{
        line1: "123 Main St",
        line2: nil,
        city: "Boston",
        state: "MA",
        postal_code: "02101",
        country: "US",
        country_code: "US"
      }

      snapshot = Backfill.Resources.Finance.Address.to_snapshot(address)

      assert snapshot["line1"] == "123 Main St"
      assert snapshot["city"] == "Boston"
      assert snapshot["state"] == "MA"
      refute Map.has_key?(snapshot, "line2")
    end

    test "returns empty map for nil" do
      assert Backfill.Resources.Finance.Address.to_snapshot(nil) == %{}
    end
  end

  # ── Customer ingest address sync ──────────────────────────────────────

  describe "customer ingest creates Address records" do
    test "ingest with billing_address creates an Address record", %{tenant: tenant} do
      canonical = %{
        "source_system" => "stripe",
        "source_id" => "cust-with-addr",
        "name" => "Addr Customer",
        "billing_address" => %{
          "line1" => "456 Elm St",
          "city" => "Chicago",
          "state" => "IL",
          "country" => "US"
        }
      }

      {:ok, customer} =
        Finance.create_canonical_customer(
          %{tenant_id: tenant.id, canonical: canonical},
          tenant: tenant.id
        )

      {:ok, addresses} =
        Finance.list_addresses_for_entity("customer", customer.id,
          authorize?: false,
          tenant: tenant.id
        )

      billing = Enum.find(addresses, &(&1.address_type == "billing"))
      assert billing != nil
      assert billing.line1 == "456 Elm St"
      assert billing.city == "Chicago"
      assert billing.state == "IL"
      assert billing.is_default_billing == true
    end

    test "ingest with shipping_address creates a shipping Address record", %{tenant: tenant} do
      canonical = %{
        "source_system" => "test",
        "source_id" => "cust-shipping-#{System.unique_integer([:positive])}",
        "name" => "Shipping Customer",
        "shipping_address" => %{
          "line1" => "789 Oak Ave",
          "city" => "Portland",
          "state" => "OR",
          "postal_code" => "97201",
          "country" => "US"
        }
      }

      {:ok, customer} =
        Finance.create_canonical_customer(
          %{tenant_id: tenant.id, canonical: canonical},
          tenant: tenant.id
        )

      {:ok, addresses} =
        Finance.list_addresses_for_entity("customer", customer.id,
          authorize?: false,
          tenant: tenant.id
        )

      shipping = Enum.find(addresses, &(&1.address_type == "shipping"))
      assert shipping != nil
      assert shipping.line1 == "789 Oak Ave"
      assert shipping.city == "Portland"
      assert shipping.state == "OR"
      assert shipping.is_default_shipping == true
      assert shipping.is_default_billing == false
    end

    test "ingest with both billing and shipping creates two Address records", %{tenant: tenant} do
      canonical = %{
        "source_system" => "test",
        "source_id" => "cust-both-#{System.unique_integer([:positive])}",
        "name" => "Both Addrs Customer",
        "billing_address" => %{
          "line1" => "100 Billing Blvd",
          "city" => "Austin",
          "state" => "TX"
        },
        "shipping_address" => %{
          "line1" => "200 Shipping St",
          "city" => "Dallas",
          "state" => "TX"
        }
      }

      {:ok, customer} =
        Finance.create_canonical_customer(
          %{tenant_id: tenant.id, canonical: canonical},
          tenant: tenant.id
        )

      {:ok, addresses} =
        Finance.list_addresses_for_entity("customer", customer.id,
          authorize?: false,
          tenant: tenant.id
        )

      billing = Enum.find(addresses, &(&1.address_type == "billing"))
      shipping = Enum.find(addresses, &(&1.address_type == "shipping"))

      assert billing != nil
      assert billing.line1 == "100 Billing Blvd"
      assert billing.is_default_billing == true

      assert shipping != nil
      assert shipping.line1 == "200 Shipping St"
      assert shipping.is_default_shipping == true
    end

    test "ingest with empty billing_address does not create Address record", %{tenant: tenant} do
      canonical = %{
        "source_system" => "test",
        "source_id" => "cust-empty-addr-#{System.unique_integer([:positive])}",
        "name" => "No Addr Customer",
        "billing_address" => %{}
      }

      {:ok, customer} =
        Finance.create_canonical_customer(
          %{tenant_id: tenant.id, canonical: canonical},
          tenant: tenant.id
        )

      {:ok, addresses} =
        Finance.list_addresses_for_entity("customer", customer.id,
          authorize?: false,
          tenant: tenant.id
        )

      assert Enum.empty?(addresses)
    end

    test "ingest with nil billing_address does not create Address record", %{tenant: tenant} do
      canonical = %{
        "source_system" => "test",
        "source_id" => "cust-nil-addr-#{System.unique_integer([:positive])}",
        "name" => "Nil Addr Customer"
      }

      {:ok, customer} =
        Finance.create_canonical_customer(
          %{tenant_id: tenant.id, canonical: canonical},
          tenant: tenant.id
        )

      {:ok, addresses} =
        Finance.list_addresses_for_entity("customer", customer.id,
          authorize?: false,
          tenant: tenant.id
        )

      assert Enum.empty?(addresses)
    end

    test "re-ingest does not create duplicate addresses", %{tenant: tenant} do
      source_id = "cust-reingest-#{System.unique_integer([:positive])}"

      canonical = %{
        "source_system" => "stripe",
        "source_id" => source_id,
        "name" => "Reingest Customer",
        "billing_address" => %{
          "line1" => "Original St",
          "city" => "Boston",
          "state" => "MA"
        }
      }

      {:ok, customer} =
        Finance.create_canonical_customer(
          %{tenant_id: tenant.id, canonical: canonical},
          tenant: tenant.id
        )

      # Re-ingest — should not create a second address
      {:ok, _customer} =
        Finance.create_canonical_customer(
          %{tenant_id: tenant.id, canonical: canonical},
          tenant: tenant.id
        )

      {:ok, addresses} =
        Finance.list_addresses_for_entity("customer", customer.id,
          authorize?: false,
          tenant: tenant.id
        )

      billing_addrs = Enum.filter(addresses, &(&1.address_type == "billing"))
      assert length(billing_addrs) == 1
    end
  end

  # ── Vendor ingest address sync ──────────────────────────────────────

  describe "vendor ingest creates Address records" do
    test "ingest with address creates a billing Address record", %{tenant: tenant} do
      {:ok, vendor} =
        Backfill.Domains.Ledger.create_canonical_vendor(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "vendor-addr-#{System.unique_integer([:positive])}",
            name: "Addr Vendor",
            address: %{
              "line1" => "321 Vendor Ln",
              "city" => "Seattle",
              "state" => "WA",
              "postal_code" => "98101",
              "country" => "US"
            }
          },
          tenant: tenant.id
        )

      {:ok, addresses} =
        Finance.list_addresses_for_entity("vendor", vendor.id,
          authorize?: false,
          tenant: tenant.id
        )

      assert length(addresses) == 1
      addr = hd(addresses)
      assert addr.line1 == "321 Vendor Ln"
      assert addr.city == "Seattle"
      assert addr.state == "WA"
      assert addr.address_type == "billing"
      assert addr.is_default_billing == true
    end

    test "ingest with empty address does not create Address record", %{tenant: tenant} do
      {:ok, vendor} =
        Backfill.Domains.Ledger.create_canonical_vendor(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "vendor-empty-#{System.unique_integer([:positive])}",
            name: "No Addr Vendor",
            address: %{}
          },
          tenant: tenant.id
        )

      {:ok, addresses} =
        Finance.list_addresses_for_entity("vendor", vendor.id,
          authorize?: false,
          tenant: tenant.id
        )

      assert Enum.empty?(addresses)
    end

    test "ingest with nil address does not create Address record", %{tenant: tenant} do
      {:ok, vendor} =
        Backfill.Domains.Ledger.create_canonical_vendor(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "vendor-nil-#{System.unique_integer([:positive])}",
            name: "Nil Addr Vendor"
          },
          tenant: tenant.id
        )

      {:ok, addresses} =
        Finance.list_addresses_for_entity("vendor", vendor.id,
          authorize?: false,
          tenant: tenant.id
        )

      assert Enum.empty?(addresses)
    end

    test "vendor re-ingest does not create duplicate addresses", %{tenant: tenant} do
      source_id = "vendor-reingest-#{System.unique_integer([:positive])}"

      {:ok, vendor} =
        Backfill.Domains.Ledger.create_canonical_vendor(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: source_id,
            name: "Reingest Vendor",
            address: %{"line1" => "Original Ln", "city" => "Denver", "state" => "CO"}
          },
          tenant: tenant.id
        )

      # Re-ingest — should not create a second address
      {:ok, _vendor} =
        Backfill.Domains.Ledger.create_canonical_vendor(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: source_id,
            name: "Reingest Vendor",
            address: %{"line1" => "Original Ln", "city" => "Denver", "state" => "CO"}
          },
          tenant: tenant.id
        )

      {:ok, addresses} =
        Finance.list_addresses_for_entity("vendor", vendor.id,
          authorize?: false,
          tenant: tenant.id
        )

      assert length(addresses) == 1
    end
  end

  # ── Invoice billing address snapshots ───────────────────────────────

  describe "invoice billing address snapshot" do
    test "invoice ingest snapshots customer default billing address", %{tenant: tenant} do
      # Create a customer with a billing address
      {:ok, customer} =
        Finance.create_canonical_customer(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "test",
              "source_id" => "cust-inv-snap-#{System.unique_integer([:positive])}",
              "name" => "Snapshot Customer",
              "billing_address" => %{
                "line1" => "500 Invoice Way",
                "city" => "Miami",
                "state" => "FL",
                "postal_code" => "33101",
                "country" => "US"
              }
            }
          },
          tenant: tenant.id
        )

      # Create an invoice for this customer
      {:ok, invoice} =
        ingest_canonical_invoice(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "test",
              "source_id" => "inv-snap-#{System.unique_integer([:positive])}",
              "customer_id" => customer.id,
              "total_amount" => "100.00",
              "currency" => "USD"
            }
          },
          tenant: tenant.id
        )

      # Reload invoice to get snapshotted fields
      {:ok, reloaded} =
        Finance.get_canonical_invoice(invoice.id, tenant: tenant.id)

      assert reloaded.billing_state == "FL"
      assert reloaded.billing_country_code == "US"
      assert reloaded.billing_address["line1"] == "500 Invoice Way"
      assert reloaded.billing_address["city"] == "Miami"
    end

    test "invoice without customer does not snapshot", %{tenant: tenant} do
      {:ok, invoice} =
        ingest_canonical_invoice(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "test",
              "source_id" => "inv-no-cust-#{System.unique_integer([:positive])}",
              "total_amount" => "50.00",
              "currency" => "USD"
            }
          },
          tenant: tenant.id
        )

      {:ok, reloaded} =
        Finance.get_canonical_invoice(invoice.id, tenant: tenant.id)

      assert is_nil(reloaded.billing_state)
      assert is_nil(reloaded.billing_address)
    end

    test "invoice for customer without address does not snapshot", %{tenant: tenant} do
      # Customer with no address
      {:ok, customer} =
        Finance.create_canonical_customer(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "test",
              "source_id" => "cust-no-addr-inv-#{System.unique_integer([:positive])}",
              "name" => "No Addr Customer"
            }
          },
          tenant: tenant.id
        )

      {:ok, invoice} =
        ingest_canonical_invoice(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "test",
              "source_id" => "inv-no-addr-#{System.unique_integer([:positive])}",
              "customer_id" => customer.id,
              "total_amount" => "75.00",
              "currency" => "USD"
            }
          },
          tenant: tenant.id
        )

      {:ok, reloaded} =
        Finance.get_canonical_invoice(invoice.id, tenant: tenant.id)

      assert is_nil(reloaded.billing_state)
    end

    test "re-ingest does not overwrite existing snapshot", %{tenant: tenant} do
      {:ok, customer} =
        Finance.create_canonical_customer(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "test",
              "source_id" => "cust-reinv-#{System.unique_integer([:positive])}",
              "name" => "Reingest Inv Customer",
              "billing_address" => %{
                "line1" => "First Snapshot St",
                "city" => "NYC",
                "state" => "NY",
                "country" => "US"
              }
            }
          },
          tenant: tenant.id
        )

      inv_source_id = "inv-reingest-#{System.unique_integer([:positive])}"

      {:ok, invoice} =
        ingest_canonical_invoice(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "test",
              "source_id" => inv_source_id,
              "customer_id" => customer.id,
              "total_amount" => "200.00",
              "currency" => "USD"
            }
          },
          tenant: tenant.id
        )

      {:ok, first_load} =
        Finance.get_canonical_invoice(invoice.id, tenant: tenant.id)

      assert first_load.billing_state == "NY"

      # Now update the customer's address
      {:ok, [billing_addr]} =
        Finance.get_default_billing_address("customer", customer.id,
          authorize?: false,
          tenant: tenant.id
        )

      Finance.update_address(
        billing_addr,
        %{state: "CA", city: "LA"},
        authorize?: false,
        tenant: tenant.id
      )

      # Re-ingest the invoice
      {:ok, _reinvoice} =
        ingest_canonical_invoice(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "test",
              "source_id" => inv_source_id,
              "customer_id" => customer.id,
              "total_amount" => "200.00",
              "currency" => "USD"
            }
          },
          tenant: tenant.id
        )

      {:ok, second_load} =
        Finance.get_canonical_invoice(invoice.id, tenant: tenant.id)

      # Should still have the original snapshot
      assert second_load.billing_state == "NY"
    end
  end

  # ── ClearAddressDefaults edge cases ─────────────────────────────────

  describe "ClearAddressDefaults on update" do
    test "updating an address to be default billing clears previous default", %{
      tenant: tenant,
      customer: customer
    } do
      addr1 =
        create_address!(tenant, %{
          addressable_type: "customer",
          addressable_id: customer.id,
          is_default_billing: true,
          line1: "Default 1",
          source_system: "test",
          source_id: "clear-upd-1"
        })

      addr2 =
        create_address!(tenant, %{
          addressable_type: "customer",
          addressable_id: customer.id,
          is_default_billing: false,
          line1: "Not Default",
          source_system: "test",
          source_id: "clear-upd-2"
        })

      # Update addr2 to be default
      {:ok, _updated} =
        Finance.update_address(
          addr2,
          %{is_default_billing: true},
          authorize?: false,
          tenant: tenant.id
        )

      {:ok, reloaded1} = Finance.get_address(addr1.id, authorize?: false, tenant: tenant.id)
      assert reloaded1.is_default_billing == false
    end

    test "clearing does not affect addresses of different entities", %{tenant: tenant} do
      cust1 =
        create_customer!(tenant, %{
          "source_id" => "cust-iso-1-#{System.unique_integer([:positive])}",
          "name" => "Customer 1"
        })

      cust2 =
        create_customer!(tenant, %{
          "source_id" => "cust-iso-2-#{System.unique_integer([:positive])}",
          "name" => "Customer 2"
        })

      addr_cust1 =
        create_address!(tenant, %{
          addressable_type: "customer",
          addressable_id: cust1.id,
          is_default_billing: true,
          line1: "Cust1 Billing",
          source_system: "test",
          source_id: "iso-addr-1"
        })

      # Creating a default billing for cust2 should NOT clear cust1's default
      _addr_cust2 =
        create_address!(tenant, %{
          addressable_type: "customer",
          addressable_id: cust2.id,
          is_default_billing: true,
          line1: "Cust2 Billing",
          source_system: "test",
          source_id: "iso-addr-2"
        })

      {:ok, reloaded} = Finance.get_address(addr_cust1.id, authorize?: false, tenant: tenant.id)
      assert reloaded.is_default_billing == true
    end

    test "setting both default billing and shipping on create works", %{
      tenant: tenant,
      customer: customer
    } do
      addr =
        create_address!(tenant, %{
          addressable_type: "customer",
          addressable_id: customer.id,
          is_default_billing: true,
          is_default_shipping: true,
          line1: "Both Defaults",
          source_system: "test",
          source_id: "both-defaults"
        })

      {:ok, reloaded} = Finance.get_address(addr.id, authorize?: false, tenant: tenant.id)
      assert reloaded.is_default_billing == true
      assert reloaded.is_default_shipping == true
    end
  end

  # ── Cross-tenant isolation ──────────────────────────────────────────

  describe "cross-tenant address isolation" do
    test "addresses from tenant A are not visible to tenant B", %{
      tenant: tenant_a,
      customer: customer_a
    } do
      create_address!(tenant_a, %{
        addressable_type: "customer",
        addressable_id: customer_a.id,
        line1: "Tenant A Only",
        source_system: "test",
        source_id: "tenant-iso-1"
      })

      tenant_b = TenantsFixtures.tenant_fixture()

      {:ok, addresses_b} =
        Finance.list_addresses(authorize?: false, tenant: tenant_b.id)

      refute Enum.any?(addresses_b, &(&1.line1 == "Tenant A Only"))
    end
  end

  # ── Destroy ─────────────────────────────────────────────────────────

  describe "destroy_address/2" do
    test "destroys an address", %{tenant: tenant, customer: customer} do
      addr =
        create_address!(tenant, %{
          addressable_type: "customer",
          addressable_id: customer.id,
          line1: "To Delete",
          source_system: "test",
          source_id: "destroy-1"
        })

      assert :ok = Finance.destroy_address(addr, authorize?: false, tenant: tenant.id)

      assert {:error, _} = Finance.get_address(addr.id, authorize?: false, tenant: tenant.id)
    end
  end
end
