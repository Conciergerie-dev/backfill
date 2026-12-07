# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.AccountReactorTest do
  use Backfill.DataCase, async: true

  alias Ash
  alias Backfill.Inbound.Finance.AccountReactor
  alias Backfill.Resources.Finance.Account
  alias Backfill.TenantsFixtures
  alias Reactor

  describe "Reactor.run/2" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()
      %{tenant: tenant}
    end

    test "persists account document", %{tenant: tenant} do
      params = valid_payload()

      assert {:ok, result} = Reactor.run(AccountReactor, %{tenant: tenant, payload: params})

      assert result.document_type == "account"
      assert result.document_id != nil
      assert result.document_version_id == nil
      assert result.payload_hash != nil

      # Verify the account was created
      account = Ash.get!(Account, result.document_id, tenant: tenant.id)
      assert account.name == "Test Account"
    end

    test "computes deterministic payload hash", %{tenant: tenant} do
      # Run twice with different account_ids and codes
      unique1 = System.unique_integer([:positive])
      unique2 = System.unique_integer([:positive])

      params1 = %{
        "account_id" => "acct_hash_1_#{unique1}",
        "name" => "Hash Test Account 1",
        "code" => "H#{unique1}"
      }

      params2 = %{
        "account_id" => "acct_hash_2_#{unique2}",
        "name" => "Hash Test Account 2",
        "code" => "H#{unique2}"
      }

      assert {:ok, first} = Reactor.run(AccountReactor, %{tenant: tenant, payload: params1})
      assert {:ok, second} = Reactor.run(AccountReactor, %{tenant: tenant, payload: params2})

      # Different account_ids should result in different hashes
      refute first.payload_hash == second.payload_hash

      # But hash should be present and non-nil
      assert first.payload_hash != nil
      assert second.payload_hash != nil
    end

    test "creates account with all core fields", %{tenant: tenant} do
      params = %{
        "account_id" => "acct_full_test",
        "name" => "Full Test Account",
        "code" => "1000",
        "type" => "asset",
        "sub_type" => "bank",
        "description" => "Main checking account",
        "active" => true
      }

      assert {:ok, result} = Reactor.run(AccountReactor, %{tenant: tenant, payload: params})

      account = Ash.get!(Account, result.document_id, tenant: tenant.id)
      assert account.name == "Full Test Account"
      assert account.code == "1000"
      assert account.type == "asset"
    end

    test "returns validation errors for invalid payloads", %{tenant: tenant} do
      # Missing required fields
      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(AccountReactor, %{tenant: tenant, payload: %{}})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "returns validation errors for missing name", %{tenant: tenant} do
      params = valid_payload() |> Map.delete("name")

      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(AccountReactor, %{tenant: tenant, payload: params})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "creates account with metadata", %{tenant: tenant} do
      params =
        valid_payload()
        |> Map.put("metadata", %{"imported_from" => "quickbooks", "qbo_id" => "123"})

      assert {:ok, result} = Reactor.run(AccountReactor, %{tenant: tenant, payload: params})

      account = Ash.get!(Account, result.document_id, tenant: tenant.id)
      assert account.metadata["imported_from"] == "quickbooks"
    end
  end

  defp valid_payload do
    %{
      "account_id" => "acct_#{System.unique_integer([:positive])}",
      "name" => "Test Account"
    }
  end
end
