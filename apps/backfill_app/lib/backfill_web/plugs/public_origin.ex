# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.PublicOrigin do
  @moduledoc "Enforces HTTPS when configured; the HTTP listener is private to the TLS proxy."

  alias BackfillWeb.Endpoint

  def init(opts), do: opts

  def call(%{request_path: path} = conn, _opts) when path in ["/health", "/ready"], do: conn

  def call(conn, _opts) do
    case URI.parse(Endpoint.url()) do
      %{scheme: "https", host: host, port: port} ->
        opts = Plug.SSL.init(host: host, port: port, hsts: true, rewrite_on: [:x_forwarded_proto])
        Plug.SSL.call(conn, opts)

      _ ->
        conn
    end
  end
end
