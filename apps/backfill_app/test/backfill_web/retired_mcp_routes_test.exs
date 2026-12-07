# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.RetiredMcpRoutesTest do
  use ExUnit.Case, async: true

  test "MCP transport, discovery, consent, and documentation routes are absent" do
    for host <- ["mcp.localhost", "app.localhost", "api.localhost"],
        {method, path} <- [
          {"POST", "/mcp"},
          {"GET", "/.well-known/oauth-protected-resource"},
          {"GET", "/.well-known/oauth-authorization-server"},
          {"GET", "/.well-known/openid-configuration"},
          {"POST", "/auth/mcp/token"},
          {"POST", "/auth/mcp/register"},
          {"GET", "/auth/mcp/consent"},
          {"POST", "/auth/mcp/consent"},
          {"GET", "/docs/mcp"}
        ] do
      assert Phoenix.Router.route_info(BackfillWeb.Router, method, path, host) == :error
    end

    assert Phoenix.Router.route_info(BackfillWeb.Router, "POST", "/", "mcp.localhost") == :error
  end

  test "REST documentation remains available" do
    assert %{plug: BackfillWeb.DocsController, plug_opts: :index} =
             Phoenix.Router.route_info(BackfillWeb.Router, "GET", "/docs/api", "app.localhost")
  end
end
