# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.ConnectionsTest do
  use Backfill.DataCase, async: false

  alias Backfill.AccountsFixtures
  alias Backfill.Connectors.{Connections, Imports, Registry}
  alias Backfill.Domains.{Import, Platform}
  alias Backfill.Repo
  alias Backfill.Resources.Tenant
  alias Backfill.Secrets
  alias Backfill.Test.SettingsConnector

  setup do
    original = Application.get_env(:backfill_core, Registry, [])

    Application.put_env(:backfill_core, Registry, [
      {SettingsConnector,
       package_digest: String.duplicate("a", 64), source_revision: "settings-fixture"}
    ])

    on_exit(fn -> Application.put_env(:backfill_core, Registry, original) end)
    {_user, tenant, _membership, actor} = AccountsFixtures.admin_fixture()
    %{tenant: tenant, actor: actor}
  end

  test "saves settings, encrypted credentials and native schedules together", context do
    assert {:ok, connection} =
             Connections.create(context.tenant.id, "native_settings_bank", params(),
               actor: context.actor
             )

    assert connection.connector == "native_settings_bank"
    assert connection.config["settings"] == %{"account_ids" => "credit-1"}
    refute inspect(connection.config) =~ "synthetic-token"
    assert {:ok, ["api_token"]} = Connections.secret_names(connection, actor: context.actor)

    assert Secrets.get_by_ref(%Tenant{id: context.tenant.id}, connection.secret_ref, "api_token").encrypted_value ==
             "synthetic-token"

    assert {:ok, [schedule]} =
             Import.list_scheduled_for_connection("native_settings_bank", "primary",
               tenant: context.tenant.id,
               authorize?: false
             )

    assert schedule.config["source"] == "native_connector"
    assert schedule.config["nativeConnectionId"] == connection.id
  end

  test "invalid settings, credentials or schedules cannot leave partial connections", context do
    for invalid <- [
          put_in(params(), ["settings", "unknown"], true),
          put_in(params(), ["settings", "import_start_date"], "2026-02-30"),
          Map.put(params(), "secrets", %{}),
          put_in(params(), ["streams", "bank_transactions", "schedule"], "invalid cron"),
          put_in(params(), ["secrets", "undeclared"], "no"),
          put_in(params(), ["streams", "bank_transactions"], "invalid"),
          put_in(params(), ["streams", "unknown"], %{}),
          Map.put(params(), "streams", [])
        ] do
      assert {:error, _} =
               Connections.create(context.tenant.id, "native_settings_bank", invalid,
                 actor: context.actor
               )

      assert {:ok, []} = Connections.list(context.tenant.id, actor: context.actor)
    end
  end

  test "updates preserve IDs and blank credentials while disabling cancels schedules", context do
    assert {:ok, original} =
             Connections.create(context.tenant.id, "native_settings_bank", params(),
               actor: context.actor
             )

    edited =
      params()
      |> Map.put("connection_id", "forged")
      |> Map.put("label", "Team cards")
      |> Map.put("secrets", %{"api_token" => ""})
      |> Map.put("enabled", false)

    assert {:ok, updated} =
             Connections.update(context.tenant.id, original.id, edited, actor: context.actor)

    assert updated.id == original.id
    assert updated.connection_id == original.connection_id
    assert updated.secret_ref == original.secret_ref

    assert updated.config["nativeCredentialRevision"] ==
             original.config["nativeCredentialRevision"]

    assert updated.label == "Team cards"
    refute updated.enabled

    assert Secrets.get_by_ref(%Tenant{id: context.tenant.id}, updated.secret_ref, "api_token").encrypted_value ==
             "synthetic-token"

    assert {:ok, []} =
             Import.list_scheduled_for_connection("native_settings_bank", "primary",
               tenant: context.tenant.id,
               authorize?: false
             )
  end

  test "credential rotation updates the same secret and removal revokes it", context do
    assert {:ok, connection} =
             Connections.create(context.tenant.id, "native_settings_bank", params(),
               actor: context.actor
             )

    assert {:ok, pending, nil} =
             Imports.enqueue(context.tenant.id, connection.id, "bank_transactions",
               start: false,
               actor: context.actor
             )

    original =
      Secrets.get_by_ref(%Tenant{id: context.tenant.id}, connection.secret_ref, "api_token")

    assert {:ok, updated} =
             Connections.update(
               context.tenant.id,
               connection.id,
               put_in(params(), ["secrets", "api_token"], "rotated-token"),
               actor: context.actor
             )

    rotated = Secrets.get_by_ref(%Tenant{id: context.tenant.id}, updated.secret_ref, "api_token")

    assert updated.config["nativeCredentialRevision"] !=
             connection.config["nativeCredentialRevision"]

    assert Import.get_import_job!(pending.id, tenant: context.tenant.id, authorize?: false).status ==
             :cancelled

    assert rotated.id == original.id
    assert rotated.encrypted_value == "rotated-token"

    assert {:ok, _} =
             Connections.delete(context.tenant.id, connection.id, actor: context.actor)

    assert is_nil(
             Secrets.get_by_ref(
               %Tenant{id: context.tenant.id},
               connection.secret_ref,
               "api_token"
             )
           )

    assert {:ok, archived} =
             Platform.get_connection(connection.id, tenant: context.tenant.id, authorize?: false)

    refute archived.enabled
    assert archived.config["nativeArchived"]
    assert {:ok, []} = Connections.list(context.tenant.id, actor: context.actor)

    assert {:ok, historical} =
             Connections.get(context.tenant.id, connection.id, actor: context.actor)

    assert historical.id == connection.id

    assert {:error, _} =
             Connections.update(
               context.tenant.id,
               connection.id,
               Map.put(params(), "secrets", %{}),
               actor: context.actor
             )

    assert {:ok, reconnected} =
             Connections.update(context.tenant.id, connection.id, params(), actor: context.actor)

    assert reconnected.id == connection.id
    refute reconnected.config["nativeArchived"]
    assert {:ok, [_connection]} = Connections.list(context.tenant.id, actor: context.actor)
  end

  test "members and actors from another tenant cannot change connections", context do
    assert {:ok, connection} =
             Connections.create(context.tenant.id, "native_settings_bank", params(),
               actor: context.actor
             )

    {_user, tenant, _membership, other_actor} = AccountsFixtures.admin_fixture()
    Repo.put_tenant(context.tenant.id)

    {_user, _tenant, _membership, member} =
      AccountsFixtures.member_fixture(%{tenant: context.tenant})

    assert {:error, _} =
             Connections.create(context.tenant.id, "native_settings_bank", params(),
               actor: member
             )

    assert {:error, _} =
             Connections.update(context.tenant.id, connection.id, params(), actor: member)

    assert {:error, _} = Connections.delete(context.tenant.id, connection.id, actor: member)
    assert {:error, _} = Connections.get(tenant.id, connection.id, actor: other_actor)

    assert {:error, _} =
             Connections.update(context.tenant.id, connection.id, params(), actor: other_actor)
  end

  defp params do
    %{
      "label" => "Native settings primary",
      "connection_id" => "primary",
      "enabled" => true,
      "settings" => %{"account_ids" => "credit-1"},
      "secrets" => %{"api_token" => "synthetic-token"},
      "streams" => %{
        "bank_transactions" => %{"enabled" => true, "schedule" => "0 */6 * * *"}
      }
    }
  end
end
