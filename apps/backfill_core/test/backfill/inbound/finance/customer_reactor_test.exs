# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.CustomerReactorTest do
  use Backfill.DataCase, async: true

  alias Ash
  alias Backfill.Inbound.Finance.CustomerReactor
  alias Backfill.Resources.Finance.Customer
  alias Backfill.TenantsFixtures
  alias Reactor

  describe "Reactor.run/2" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()
      %{tenant: tenant}
    end

    test "persists customer document", %{tenant: tenant} do
      params = valid_payload()

      assert {:ok, result} = Reactor.run(CustomerReactor, %{tenant: tenant, payload: params})

      assert result.document_type == "customer"
      assert result.document_id != nil
      assert result.document_version_id == nil
      assert result.payload_hash != nil

      # Verify the customer was created
      customer = Ash.get!(Customer, result.document_id, tenant: tenant.id)
      assert customer.name == "Acme Corp"
      assert customer.email == "contact@acme.com"
    end

    test "returns same payload hash for identical payloads", %{tenant: tenant} do
      params = valid_payload()

      assert {:ok, first} = Reactor.run(CustomerReactor, %{tenant: tenant, payload: params})
      assert {:ok, second} = Reactor.run(CustomerReactor, %{tenant: tenant, payload: params})

      # Both should have same payload hash since input is identical
      assert first.payload_hash == second.payload_hash
    end

    test "creates customer with all core fields", %{tenant: tenant} do
      params = %{
        "customer_id" => "cust_full_test",
        "name" => "Full Test Corp",
        "email" => "test@fulltest.com",
        "phone" => "+1-555-9999"
      }

      assert {:ok, result} = Reactor.run(CustomerReactor, %{tenant: tenant, payload: params})

      customer = Ash.get!(Customer, result.document_id, tenant: tenant.id)
      assert customer.name == "Full Test Corp"
      assert customer.email == "test@fulltest.com"
      assert customer.phone == "+1-555-9999"
    end

    test "returns validation errors for invalid payloads", %{tenant: tenant} do
      # Missing required fields
      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(CustomerReactor, %{tenant: tenant, payload: %{}})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "returns validation errors for missing name", %{tenant: tenant} do
      params = valid_payload() |> Map.delete("name")

      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(CustomerReactor, %{tenant: tenant, payload: params})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "creates customer with optional fields", %{tenant: tenant} do
      params =
        valid_payload()
        |> Map.merge(%{
          "phone" => "+1-555-0123",
          "currency" => "USD",
          "metadata" => %{"source" => "import"}
        })

      assert {:ok, result} = Reactor.run(CustomerReactor, %{tenant: tenant, payload: params})

      customer = Ash.get!(Customer, result.document_id, tenant: tenant.id)
      assert customer.phone == "+1-555-0123"
      assert customer.currency == "USD"
    end
  end

  defp valid_payload do
    %{
      "customer_id" => "cust_#{System.unique_integer([:positive])}",
      "name" => "Acme Corp",
      "email" => "contact@acme.com"
    }
  end
end
