# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.OpenAPIController do
  @moduledoc """
  Serves the OpenAPI 3.1 JSON spec at `GET /openapi.json`.
  """
  use BackfillWeb, :controller

  def spec(conn, _params) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(200, Backfill.OpenAPI.spec_json())
  end
end
