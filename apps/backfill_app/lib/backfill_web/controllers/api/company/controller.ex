# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Company.Controller do
  @moduledoc "The company an API key belongs to (fork of Backfill), so a client needs only its key."
  use BackfillWeb, :controller

  plug(
    BackfillWeb.Plugs.RequireScope,
    scopes: ["finance:read", "finance:write", "reports:read", "documents:write"]
  )

  def show(conn, _params) do
    tenant = conn.assigns.current_tenant
    json(conn, %{object: "company", id: tenant.id, name: tenant.name})
  end
end
