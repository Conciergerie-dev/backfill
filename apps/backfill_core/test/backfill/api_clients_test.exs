# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.ApiClientsTest do
  use Backfill.DataCase, async: true

  alias Backfill.ApiClients
  alias Backfill.Repo
  import Backfill.ApiClientsFixtures
  import Backfill.TenantsFixtures

  setup do
    tenant = tenant_fixture()
    Repo.put_tenant(tenant.id)
    {:ok, tenant: tenant}
  end

  describe "create_api_client/1" do
    test "creates an API client with valid attributes", %{tenant: tenant} do
      token_data = ApiClients.generate_token()

      attrs = %{
        name: "Test Client",
        token_hash: token_data.token_hash,
        token_prefix: token_data.token_prefix,
        tenant_id: tenant.id,
        scopes: ["finance:read"]
      }

      assert {:ok, client} = ApiClients.create_api_client(attrs)
      assert client.name == "Test Client"
      assert client.token_hash == token_data.token_hash
      assert client.tenant_id == tenant.id
      assert %DateTime{} = client.expires_at
      assert is_nil(client.revoked_at)
      assert is_nil(client.last_used_at)
    end

    test "preserves explicit last_used_at", %{tenant: tenant} do
      token_data = ApiClients.generate_token()
      last_used_at = ~U[2026-07-01 10:30:00Z]

      attrs = %{
        name: "Previously Used Client",
        token_hash: token_data.token_hash,
        token_prefix: token_data.token_prefix,
        tenant_id: tenant.id,
        scopes: ["finance:read"],
        last_used_at: last_used_at
      }

      assert {:ok, client} = ApiClients.create_api_client(attrs)
      assert DateTime.compare(client.last_used_at, last_used_at) == :eq
    end

    test "fails with no scopes", %{tenant: tenant} do
      token_data = ApiClients.generate_token()

      attrs = %{
        name: "No Scopes",
        token_hash: token_data.token_hash,
        token_prefix: token_data.token_prefix,
        tenant_id: tenant.id,
        scopes: []
      }

      assert {:error, changeset} = ApiClients.create_api_client(attrs)
      assert {"must include at least one scope", _} = changeset.errors[:scopes]
    end

    test "fails with duplicate token_hash", %{tenant: tenant} do
      token_data = ApiClients.generate_token()

      attrs = %{
        name: "Client 1",
        token_hash: token_data.token_hash,
        token_prefix: token_data.token_prefix,
        tenant_id: tenant.id,
        scopes: ["finance:read"]
      }

      assert {:ok, _} = ApiClients.create_api_client(attrs)
      assert {:error, changeset} = ApiClients.create_api_client(%{attrs | name: "Client 2"})
      assert {"has already been taken", _} = changeset.errors[:token_hash]
    end
  end

  describe "get_by_token/1" do
    test "returns client with attached tenant", %{tenant: tenant} do
      token_data = ApiClients.generate_token()

      {:ok, client} =
        ApiClients.create_api_client(%{
          name: "Test Client",
          token_hash: token_data.token_hash,
          token_prefix: token_data.token_prefix,
          tenant_id: tenant.id,
          scopes: ["finance:read"]
        })

      found = ApiClients.get_by_token(token_data.token)
      assert found.id == client.id
      assert found.tenant.id == tenant.id
      assert %DateTime{} = found.last_used_at
    end

    test "returns nil for non-existent token" do
      assert is_nil(ApiClients.get_by_token("bf_live_nonexistenttoken123456"))
    end

    test "returns nil for expired token", %{tenant: tenant} do
      token_data = ApiClients.generate_token()

      {:ok, _client} =
        ApiClients.create_api_client(%{
          name: "Expired Client",
          token_hash: token_data.token_hash,
          token_prefix: token_data.token_prefix,
          tenant_id: tenant.id,
          scopes: ["finance:read"],
          expires_at: DateTime.add(DateTime.utc_now(), -60, :second)
        })

      assert is_nil(ApiClients.get_by_token(token_data.token))
    end

    test "returns nil for revoked token", %{tenant: tenant} do
      token_data = ApiClients.generate_token()

      {:ok, client} =
        ApiClients.create_api_client(%{
          name: "Revoked Client",
          token_hash: token_data.token_hash,
          token_prefix: token_data.token_prefix,
          tenant_id: tenant.id,
          scopes: ["finance:read"]
        })

      assert {:ok, revoked} = ApiClients.revoke_api_client(client)
      assert %DateTime{} = revoked.revoked_at
      assert is_nil(ApiClients.get_by_token(token_data.token))
    end

    test "throttles last_used_at touch", %{tenant: tenant} do
      last_used_at =
        DateTime.utc_now()
        |> DateTime.add(-120, :second)
        |> DateTime.truncate(:microsecond)

      client =
        api_client_fixture(%{
          tenant: tenant,
          scopes: ["finance:read"],
          last_used_at: last_used_at
        })

      found = ApiClients.get_by_token(client.token)
      assert found.id == client.id
      assert DateTime.compare(found.last_used_at, last_used_at) == :eq
    end
  end

  describe "list_for_tenant/1" do
    test "returns all clients for a tenant", %{tenant: tenant} do
      token1 = ApiClients.generate_token()
      token2 = ApiClients.generate_token()

      {:ok, client1} =
        ApiClients.create_api_client(%{
          name: "Client 1",
          token_hash: token1.token_hash,
          token_prefix: token1.token_prefix,
          tenant_id: tenant.id,
          scopes: ["finance:read"]
        })

      {:ok, client2} =
        ApiClients.create_api_client(%{
          name: "Client 2",
          token_hash: token2.token_hash,
          token_prefix: token2.token_prefix,
          tenant_id: tenant.id,
          scopes: ["finance:read"]
        })

      clients = ApiClients.list_for_tenant(tenant.id)
      assert length(clients) == 2
      client_ids = Enum.map(clients, & &1.id)
      assert client1.id in client_ids
      assert client2.id in client_ids
    end

    test "includes revoked clients for lifecycle display", %{tenant: tenant} do
      token_data = ApiClients.generate_token()

      {:ok, client} =
        ApiClients.create_api_client(%{
          name: "Revoked Client",
          token_hash: token_data.token_hash,
          token_prefix: token_data.token_prefix,
          tenant_id: tenant.id,
          scopes: ["finance:read"]
        })

      assert {:ok, revoked} = ApiClients.revoke_api_client(client)

      clients = ApiClients.list_for_tenant(tenant.id)
      assert Enum.any?(clients, &(&1.id == revoked.id and not is_nil(&1.revoked_at)))
    end

    test "returns empty list for tenant with no clients", %{tenant: tenant} do
      assert [] == ApiClients.list_for_tenant(tenant.id)
    end
  end

  describe "get_api_client/2" do
    test "returns a client only for the owning tenant", %{tenant: tenant} do
      other_tenant = tenant_fixture()
      token_data = ApiClients.generate_token()

      {:ok, client} =
        ApiClients.create_api_client(%{
          name: "Other Tenant Client",
          token_hash: token_data.token_hash,
          token_prefix: token_data.token_prefix,
          tenant_id: other_tenant.id,
          scopes: ["finance:read"]
        })

      Repo.with_tenant(tenant.id, fn ->
        assert is_nil(ApiClients.get_api_client(client.id, tenant.id))
        assert ApiClients.get_api_client(client.id, other_tenant.id).id == client.id
        assert Repo.current_tenant_id() == tenant.id
        assert Enum.map(ApiClients.list_for_tenant(other_tenant.id), & &1.id) == [client.id]
        assert Repo.current_tenant_id() == tenant.id
      end)
    end
  end

  describe "update_api_client/2" do
    test "updates name and scopes", %{tenant: tenant} do
      token_data = ApiClients.generate_token()

      {:ok, client} =
        ApiClients.create_api_client(%{
          name: "Original Name",
          token_hash: token_data.token_hash,
          token_prefix: token_data.token_prefix,
          tenant_id: tenant.id,
          scopes: ["finance:read"]
        })

      assert {:ok, updated} =
               ApiClients.update_api_client(client, %{
                 name: "Updated Name",
                 scopes: ["finance:read", "reports:read"]
               })

      assert updated.name == "Updated Name"
      assert updated.scopes == ["finance:read", "reports:read"]
      assert updated.id == client.id
    end

    test "returns error changeset for invalid attrs", %{tenant: tenant} do
      token_data = ApiClients.generate_token()

      {:ok, client} =
        ApiClients.create_api_client(%{
          name: "Valid Name",
          token_hash: token_data.token_hash,
          token_prefix: token_data.token_prefix,
          tenant_id: tenant.id,
          scopes: ["finance:read"]
        })

      assert {:error, %Ecto.Changeset{}} =
               ApiClients.update_api_client(client, %{scopes: []})
    end

    test "does not allow generic updates to mutate lifecycle fields", %{tenant: tenant} do
      token_data = ApiClients.generate_token()
      revoked_at = DateTime.utc_now() |> DateTime.truncate(:microsecond)

      {:ok, client} =
        ApiClients.create_api_client(%{
          name: "Lifecycle Protected",
          token_hash: token_data.token_hash,
          token_prefix: token_data.token_prefix,
          tenant_id: tenant.id,
          scopes: ["finance:read"]
        })

      assert {:ok, updated} =
               ApiClients.update_api_client(client, %{
                 name: "Still Active",
                 revoked_at: revoked_at,
                 last_used_at: revoked_at
               })

      assert updated.name == "Still Active"
      assert is_nil(updated.revoked_at)
      assert is_nil(updated.last_used_at)
    end
  end

  describe "delete_api_client/1" do
    test "revokes the client", %{tenant: tenant} do
      token_data = ApiClients.generate_token()

      {:ok, client} =
        ApiClients.create_api_client(%{
          name: "To Delete",
          token_hash: token_data.token_hash,
          token_prefix: token_data.token_prefix,
          tenant_id: tenant.id,
          scopes: ["finance:read"]
        })

      assert {:ok, _} = ApiClients.delete_api_client(client)
      assert is_nil(ApiClients.get_api_client(client.id))
      assert is_nil(ApiClients.get_by_token(token_data.token))
    end
  end

  describe "idempotency keys" do
    test "replays completed responses for the same request", %{tenant: tenant} do
      client = api_client_fixture(%{tenant: tenant})
      request = request_fingerprint("body")

      assert {:ok, {:started, record}} =
               ApiClients.claim_idempotency_key(tenant.id, client.id, "idem-key-1", request)

      assert {:ok, _record} =
               ApiClients.complete_idempotency_record(record, %{
                 status: 201,
                 body: ~s({"ok":true}),
                 headers: %{"content-type" => "application/json"}
               })

      assert {:ok, {:replay, replay}} =
               ApiClients.claim_idempotency_key(tenant.id, client.id, "idem-key-1", request)

      assert replay.response_status == 201
      assert replay.response_body == ~s({"ok":true})
      assert replay.response_headers == %{"content-type" => "application/json"}
    end

    test "rejects same key with a different request fingerprint", %{tenant: tenant} do
      client = api_client_fixture(%{tenant: tenant})

      assert {:ok, {:started, _record}} =
               ApiClients.claim_idempotency_key(
                 tenant.id,
                 client.id,
                 "idem-key-conflict",
                 request_fingerprint("first")
               )

      assert {:error, :different_request} =
               ApiClients.claim_idempotency_key(
                 tenant.id,
                 client.id,
                 "idem-key-conflict",
                 request_fingerprint("second")
               )
    end

    test "scopes keys by API client", %{tenant: tenant} do
      first_client = api_client_fixture(%{tenant: tenant})
      second_client = api_client_fixture(%{tenant: tenant})
      request = request_fingerprint("body")

      assert {:ok, {:started, first_record}} =
               ApiClients.claim_idempotency_key(
                 tenant.id,
                 first_client.id,
                 "shared-key",
                 request
               )

      assert {:ok, {:started, second_record}} =
               ApiClients.claim_idempotency_key(
                 tenant.id,
                 second_client.id,
                 "shared-key",
                 request
               )

      assert first_record.api_client_id == first_client.id
      assert second_record.api_client_id == second_client.id
    end
  end

  describe "generate_token/0" do
    test "generates unique token with prefix" do
      token1 = ApiClients.generate_token()
      token2 = ApiClients.generate_token()

      assert String.starts_with?(token1.token, "bf_live_")
      assert String.starts_with?(token2.token, "bf_live_")
      assert token1.token != token2.token
      assert token1.token_hash != token2.token_hash
      assert byte_size(token1.token) > 30
      assert String.ends_with?(token1.token_prefix, "...")
    end
  end

  defp request_fingerprint(body) do
    %{
      method: "POST",
      path: "/v1/accounts",
      query_string: "",
      request_hash: :crypto.hash(:sha256, body)
    }
  end
end
