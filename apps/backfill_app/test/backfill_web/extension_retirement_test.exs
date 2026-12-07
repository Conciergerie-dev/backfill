# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ExtensionRetirementTest do
  use ExUnit.Case, async: true

  test "the router exposes native bookkeeping and connectors without tenant executable routes" do
    routes = BackfillWeb.Router.__routes__()
    paths = Enum.map(routes, & &1.path)

    refute Enum.any?(paths, &String.starts_with?(&1, "/extensions"))
    refute Enum.any?(paths, &String.starts_with?(&1, "/v1/extensions"))
    refute "/connectors/legacy/configure/:connector" in paths
    refute "/connectors/runtime/:id/edit" in paths
    refute "/webhooks/stripe/:connection_id" in paths

    for path <- [
          "/invoices",
          "/credit-memos",
          "/vendor-credits",
          "/connectors/:id/edit",
          "/connectors/diagnostics/:id"
        ] do
      assert path in paths
    end
  end
end
