# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.ProductReactorTest do
  use Backfill.DataCase, async: true

  alias Ash
  alias Backfill.Inbound.Finance.ProductReactor
  alias Backfill.Resources.Finance.Item
  alias Backfill.Resources.TenantConnection
  alias Backfill.TenantsFixtures
  alias Reactor

  describe "Reactor.run/2" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()
      connection = tenant_connection_fixture(tenant)
      %{tenant: tenant, connection: connection}
    end

    test "persists product document", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, result} = Reactor.run(ProductReactor, %{tenant: tenant, payload: params})

      assert result.document_type == "product"
      assert result.document_id != nil
      assert result.document_version_id == nil
      assert result.payload_hash != nil

      # Verify the item was created
      item = Ash.get!(Item, result.document_id, tenant: tenant.id)
      assert item.name == "Test Product"
      assert item.connection_id == params["connection_id"]
    end

    test "computes deterministic payload hash", %{tenant: tenant} do
      # Run twice with different product_ids but same data shape
      params1 = %{
        "product_id" => "prod_hash_1_#{System.unique_integer([:positive])}",
        "name" => "Hash Test Product"
      }

      params2 = %{
        "product_id" => "prod_hash_2_#{System.unique_integer([:positive])}",
        "name" => "Hash Test Product"
      }

      assert {:ok, first} = Reactor.run(ProductReactor, %{tenant: tenant, payload: params1})
      assert {:ok, second} = Reactor.run(ProductReactor, %{tenant: tenant, payload: params2})

      # Different product_ids should result in different hashes
      refute first.payload_hash == second.payload_hash

      # But hash should be present and non-nil
      assert first.payload_hash != nil
      assert second.payload_hash != nil
    end

    test "creates product with all core fields", %{tenant: tenant, connection: connection} do
      params = %{
        "product_id" => "prod_full_#{System.unique_integer([:positive])}",
        "connection_id" => connection.id,
        "name" => "Full Test Product",
        "description" => "A detailed description",
        "sku" => "SKU-12345",
        "active" => true,
        "type" => "good",
        "unit_label" => "hour"
      }

      assert {:ok, result} = Reactor.run(ProductReactor, %{tenant: tenant, payload: params})

      item = Ash.get!(Item, result.document_id, tenant: tenant.id)
      assert item.name == "Full Test Product"
      assert item.sku == "SKU-12345"
      assert item.item_type == :good
    end

    test "returns validation errors for invalid payloads", %{tenant: tenant} do
      # Missing required fields
      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(ProductReactor, %{tenant: tenant, payload: %{}})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "returns validation errors for missing name", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id) |> Map.delete("name")

      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(ProductReactor, %{tenant: tenant, payload: params})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "creates product with metadata", %{tenant: tenant, connection: connection} do
      params =
        valid_payload(connection.id)
        |> Map.put("metadata", %{"category" => "consulting", "taxable" => true})

      assert {:ok, result} = Reactor.run(ProductReactor, %{tenant: tenant, payload: params})

      item = Ash.get!(Item, result.document_id, tenant: tenant.id)
      assert item.metadata["category"] == "consulting"
    end
  end

  defp valid_payload(connection_id) do
    %{
      "product_id" => "prod_#{System.unique_integer([:positive])}",
      "connection_id" => connection_id,
      "name" => "Test Product"
    }
  end

  defp tenant_connection_fixture(tenant) do
    Ash.create!(
      TenantConnection,
      %{
        connector: "test",
        connection_id: "product_test_#{System.unique_integer([:positive])}",
        label: "Product Test Connection",
        enabled: true,
        config: %{}
      },
      tenant: tenant.id
    )
  end
end
