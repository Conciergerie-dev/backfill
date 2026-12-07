# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.HealthControllerTest do
  use BackfillWeb.ConnCase, async: true

  describe "GET /health" do
    test "returns ok status", %{conn: conn} do
      conn = get(conn, "/health")

      assert json_response(conn, 200)["status"] == "ok"
      assert Map.has_key?(json_response(conn, 200), "timestamp")
    end
  end

  describe "GET /ready" do
    test "returns readiness status with health checks", %{conn: conn} do
      conn = get(conn, "/ready")

      # In test environment, Oban might not be running, so we accept both 200 and 503
      assert conn.status in [200, 503]

      response = json_response(conn, conn.status)
      assert response["status"] in ["ready", "not_ready"]
      assert response["checks"]["database"]["status"] == "ok"
      assert response["checks"]["oban"]["status"] in ["ok", "error"]
      assert Map.has_key?(response, "timestamp")
    end
  end
end
