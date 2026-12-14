# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ConnectorCatalogLiveTest do
  use BackfillWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Backfill.AccountsFixtures

  setup [:register_and_log_in_user]

  test "catalog links registered Mercury and Qonto and excludes retired TS providers", %{
    conn: conn
  } do
    {:ok, view, _} = live(conn, ~p"/connectors/catalog")
    assert has_element?(view, "#connector-catalog-title")
    assert has_element?(view, "a[href='/connectors/configure/mercury']")
    assert has_element?(view, "a[href='/connectors/configure/qonto']")
    refute has_element?(view, "a[href='/connectors/configure/shopify']")
    refute has_element?(view, "a[href='/connectors/configure/stripe']")
  end

  test "members cannot configure connector packages", %{conn: conn} do
    {user, tenant, membership, _actor} = AccountsFixtures.member_fixture()
    conn = log_in_user(conn, user, tenant, membership)
    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/connectors/catalog")
  end
end
