# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.RequireScopeTest do
  use BackfillWeb.ConnCase, async: true

  import Plug.Conn

  alias Backfill.Actor
  alias BackfillWeb.Plugs.RequireScope

  describe "call/2" do
    test "passes through when actor has the required scope", %{conn: conn} do
      conn =
        conn
        |> assign(:actor, actor(["reports:read"]))
        |> RequireScope.call("reports:read")

      refute conn.halted
    end

    test "returns 403 when no actor is assigned", %{conn: conn} do
      conn = RequireScope.call(conn, "reports:read")

      assert conn.halted
      assert conn.status == 403

      assert %{
               "status" => "error",
               "code" => "forbidden",
               "message" => "This endpoint requires the 'reports:read' scope"
             } = Jason.decode!(conn.resp_body)
    end

    test "returns 403 when actor lacks the required scope", %{conn: conn} do
      conn =
        conn
        |> assign(:actor, actor(["finance:read"]))
        |> RequireScope.call("reports:read")

      assert conn.halted
      assert conn.status == 403
    end

    test "passes through with a matching domain wildcard scope", %{conn: conn} do
      conn =
        conn
        |> assign(:actor, actor(["reports:*"]))
        |> RequireScope.call("reports:read")

      refute conn.halted
    end

    test "passes through with a full wildcard scope", %{conn: conn} do
      conn =
        conn
        |> assign(:actor, actor(["*"]))
        |> RequireScope.call("reports:read")

      refute conn.halted
    end

    test "passes through when a raw scope grants a derived permission", %{conn: conn} do
      conn =
        conn
        |> assign(:actor, actor(["finance:write"]))
        |> RequireScope.call("ledger:write")

      refute conn.halted
    end

    test "returns 403 when only a different domain wildcard is granted", %{conn: conn} do
      conn =
        conn
        |> assign(:actor, actor(["finance:*"]))
        |> RequireScope.call("reports:read")

      assert conn.halted
      assert conn.status == 403
    end

    test "passes through when actor has one of the accepted scopes", %{conn: conn} do
      conn =
        conn
        |> assign(:actor, actor(["finance:write"]))
        |> RequireScope.call(["ledger:write", "finance:write"])

      refute conn.halted
    end

    test "returns 403 with all accepted scopes when actor has none", %{conn: conn} do
      conn =
        conn
        |> assign(:actor, actor(["finance:read"]))
        |> RequireScope.call(["ledger:write", "finance:write"])

      assert conn.halted
      assert conn.status == 403

      assert %{"message" => message} = Jason.decode!(conn.resp_body)
      assert message =~ "ledger:write"
      assert message =~ "finance:write"
    end
  end

  defp actor(scopes) do
    Actor.for_api_client(%{id: Ecto.UUID.generate()}, scopes: scopes)
  end
end
