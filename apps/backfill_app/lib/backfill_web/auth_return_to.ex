# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.AuthReturnTo do
  @moduledoc false

  import Plug.Conn

  @session_key :return_to
  @login_path "/log-in"
  @max_return_to_bytes 1024

  def live_session(conn) do
    case safe_path(current_path(conn)) do
      nil -> %{}
      path -> %{"return_to" => path}
    end
  end

  def put_current_path(%{method: "GET"} = conn) do
    case safe_path(current_path(conn)) do
      nil -> conn
      path -> put_session(conn, @session_key, path)
    end
  end

  def put_current_path(conn), do: conn

  def put_return_to_param(conn) do
    conn = fetch_query_params(conn)

    case safe_path(conn.query_params["return_to"]) do
      nil -> conn
      path -> put_session(conn, @session_key, path)
    end
  end

  def login_path(return_to) do
    case safe_path(return_to) do
      nil -> @login_path
      path -> @login_path <> "?" <> URI.encode_query(%{"return_to" => path})
    end
  end

  def take_after_login(conn, params, fallback_path) do
    redirect_path =
      safe_path(params["return_to"]) ||
        safe_path(get_session(conn, @session_key)) ||
        fallback_path

    {delete_session(conn, @session_key), redirect_path}
  end

  def safe_path(path) when is_binary(path) do
    cond do
      byte_size(path) > @max_return_to_bytes ->
        nil

      unsafe_path_bytes?(path) ->
        nil

      true ->
        parsed = URI.parse(path)

        cond do
          not match?(%URI{scheme: nil, host: nil, path: "/" <> _}, parsed) ->
            nil

          auth_path?(parsed.path) ->
            nil

          true ->
            URI.to_string(parsed)
        end
    end
  end

  def safe_path(_), do: nil

  defp current_path(conn) do
    query = if conn.query_string == "", do: "", else: "?#{conn.query_string}"
    conn.request_path <> query
  end

  defp auth_path?(path) do
    path in ["/log-in", "/log-out", "/two-factor", "/sign-up"] or
      String.starts_with?(path, "/reset-password")
  end

  defp unsafe_path_bytes?(path) do
    String.contains?(path, "\\") or String.contains?(path, <<0>>) or
      String.match?(path, ~r/[\x00-\x1F\x7F]/)
  end
end
