# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.BodyReader do
  @moduledoc """
  Persists the raw request body so downstream plugs (e.g. HMAC auth) can reuse it.
  """
  def read_body(conn, opts) do
    case Plug.Conn.read_body(conn, opts) do
      {:ok, body, conn} ->
        conn = cache_body(conn, body)
        {:ok, body, conn}

      {:more, chunk, conn} ->
        conn = cache_body(conn, chunk)
        {:more, chunk, conn}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp cache_body(conn, chunk) do
    existing = conn.assigns[:raw_body] || ""
    new_body = existing <> chunk
    Plug.Conn.assign(conn, :raw_body, new_body)
  end
end
