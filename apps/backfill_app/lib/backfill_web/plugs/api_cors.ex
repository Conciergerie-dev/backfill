# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.ApiCors do
  @moduledoc """
  CORS for the configured instance origin and explicit additional origins.
  """

  import Plug.Conn

  @allow_methods "GET, POST, PUT, PATCH, DELETE, OPTIONS"

  @allow_headers Enum.join(
                   [
                     "authorization",
                     "content-type",
                     "idempotency-key",
                     "x-backfill-browser-api-token",
                     "x-csrf-token",
                     "x-request-id",
                     "x-requested-with",
                     "stripe-signature",
                     "webhook-id",
                     "webhook-timestamp",
                     "webhook-signature"
                   ],
                   ", "
                 )

  def init(opts), do: opts

  def call(conn, _opts) do
    origin = conn |> get_req_header("origin") |> List.first()

    cond do
      is_nil(origin) ->
        conn

      allowed_origin?(origin) ->
        conn = put_cors_headers(conn, origin)

        if preflight?(conn) do
          conn
          |> send_resp(:no_content, "")
          |> halt()
        else
          conn
        end

      preflight?(conn) ->
        conn
        |> send_resp(:forbidden, "CORS origin is not allowed")
        |> halt()

      true ->
        conn
    end
  end

  defp preflight?(conn) do
    conn.method == "OPTIONS" && get_req_header(conn, "access-control-request-method") != []
  end

  defp put_cors_headers(conn, origin) do
    requested_headers = conn |> get_req_header("access-control-request-headers") |> List.first()

    conn
    |> put_resp_header("access-control-allow-origin", origin)
    |> put_resp_header("access-control-allow-credentials", "true")
    |> put_resp_header("access-control-allow-methods", @allow_methods)
    |> put_resp_header("access-control-allow-headers", requested_headers || @allow_headers)
    |> put_resp_header("access-control-max-age", "600")
    |> put_resp_header(
      "access-control-expose-headers",
      "location, x-request-id, retry-after, idempotency-replayed"
    )
    |> put_resp_header("vary", "origin")
  end

  defp allowed_origin?(origin) do
    origin in configured_allowed_origins()
  end

  defp configured_allowed_origins do
    [BackfillWeb.Endpoint.url()]
    |> Kernel.++(
      configured_origin_list(Application.get_env(:backfill_app, :api_cors_allowed_origins))
    )
    |> Kernel.++(configured_origin_list(System.get_env("BACKFILL_API_CORS_ORIGINS")))
    |> Enum.uniq()
  end

  defp configured_origin_list(nil), do: []

  defp configured_origin_list(origins) when is_list(origins) do
    origins
    |> Enum.map(&to_string/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp configured_origin_list(origins) when is_binary(origins) do
    origins
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp configured_origin_list(_origins), do: []
end
