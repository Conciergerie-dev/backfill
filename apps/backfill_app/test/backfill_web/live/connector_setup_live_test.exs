# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ConnectorSetupLiveTest do
  use BackfillWeb.ConnCase
  import Phoenix.LiveViewTest

  alias Backfill.AccountsFixtures
  alias Backfill.Connectors.Connections
  alias Backfill.Domains.Platform
  alias Backfill.Resources.Tenant
  alias Backfill.Secrets

  setup [:register_and_log_in_user]

  test "native setup renders credentials, provider settings and schedules", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/connectors/configure/mercury")
    assert has_element?(view, "#connector-settings-form")
    assert has_element?(view, "#setup_secret_api_token[type=password]")
    assert has_element?(view, "#setup_setting_import_start_date[type=date]")
    assert has_element?(view, "#load-options-account_ids")
    assert has_element?(view, "#stream-bank_transactions-enabled")
    assert has_element?(view, "#stream-bank_transactions-schedule")
    refute has_element?(view, "#connector-oauth-client-form")
  end

  test "saving native setup separates secrets and preserves IDs on edits", %{
    conn: conn,
    tenant: tenant
  } do
    {:ok, view, _} = live(conn, ~p"/connectors/configure/mercury")
    view |> form("#connector-settings-form", setup: values()) |> render_submit()

    [connection] =
      Platform.list_connections!(tenant: tenant.id, authorize?: false)
      |> Enum.filter(&(&1.connector == "mercury"))

    assert_patch(view, ~p"/connectors/#{connection.id}/edit")
    refute render(view) =~ "synthetic-token"

    assert Secrets.get_by_ref(%Tenant{id: tenant.id}, connection.secret_ref, "api_token").encrypted_value ==
             "synthetic-token"

    original_id = connection.id

    edited =
      values()
      |> Map.put("label", "Team cards")
      |> Map.delete("connection_id")
      |> Map.put("secrets", %{"api_token" => ""})

    view |> form("#connector-settings-form", setup: edited) |> render_submit()
    updated = Platform.get_connection!(connection.id, tenant: tenant.id, authorize?: false)
    assert updated.id == original_id
    assert updated.connection_id == "primary"
    assert updated.label == "Team cards"
    refute render(view) =~ "synthetic-token"
  end

  test "invalid setup does not retain entered credentials in the rendered form", %{
    conn: conn,
    tenant: tenant
  } do
    {:ok, view, _} = live(conn, ~p"/connectors/configure/mercury")
    invalid = put_in(values(), ["settings", "import_start_date"], "2026-02-30")
    view |> form("#connector-settings-form", setup: invalid) |> render_submit()
    refute render(view) =~ "synthetic-token"

    assert [] ==
             Enum.filter(
               Platform.list_connections!(tenant: tenant.id, authorize?: false),
               &(&1.connector == "mercury")
             )
  end

  test "editing migrated frequency settings preserves their cron schedule", context do
    actor = Backfill.Actor.new(context.user, context.tenant, context.tenant_user)

    assert {:ok, connection} =
             Connections.create(context.tenant.id, "mercury", native_values(), actor: actor)

    Platform.update_connection!(
      connection,
      %{sync_settings: %{"bank_transactions" => %{"enabled" => true, "frequency" => "weekly"}}},
      tenant: context.tenant.id,
      authorize?: false
    )

    {:ok, view, _} = live(context.conn, ~p"/connectors/#{connection.id}/edit")
    assert has_element?(view, "#stream-bank_transactions-schedule[value='0 2 * * 1']")
    view |> form("#connector-settings-form", setup: %{label: "Renamed cards"}) |> render_submit()

    updated =
      Platform.get_connection!(connection.id, tenant: context.tenant.id, authorize?: false)

    assert updated.sync_settings["bank_transactions"]["schedule"] == "0 2 * * 1"
  end

  test "cross-tenant connection IDs do not expose setup or credentials", %{conn: conn} do
    {_user, other_tenant, _membership, actor} = AccountsFixtures.admin_fixture()

    assert {:ok, connection} =
             Connections.create(other_tenant.id, "mercury", native_values(), actor: actor)

    {:ok, view, _} = live(conn, ~p"/connectors/#{connection.id}/edit")
    assert has_element?(view, "#connector-error")
    refute has_element?(view, "#connector-settings-form")
    refute render(view) =~ "synthetic-token"
  end

  test "non-admin users cannot mount connector setup", %{conn: conn} do
    {user, tenant, tenant_user, _actor} = AccountsFixtures.member_fixture()
    conn = log_in_user(conn, user, tenant, tenant_user)
    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/connectors/configure/mercury")
  end

  defp values do
    %{
      "label" => "Mercury primary",
      "connection_id" => "primary",
      "enabled" => "true",
      "settings" => %{"account_ids" => "credit-1", "card_ids" => "", "import_start_date" => ""},
      "secrets" => %{"api_token" => "synthetic-token"},
      "streams" => %{
        "credit_accounts" => %{"enabled" => "false", "schedule" => "0 3 * * *"},
        "bank_transactions" => %{"enabled" => "true", "schedule" => ""}
      }
    }
  end

  defp native_values,
    do:
      values()
      |> Map.put("enabled", true)
      |> Map.put("streams", %{"bank_transactions" => %{"enabled" => true, "schedule" => ""}})
end
