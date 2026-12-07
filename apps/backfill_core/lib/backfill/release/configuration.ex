# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Release.Configuration do
  @moduledoc "Validation for the supported instance configuration."

  @doc "Keeps automatic maintenance on the application's database and TLS configuration."
  def migration_database_url!(database_url, migration_url) when migration_url in [nil, ""],
    do: database_url

  def migration_database_url!(database_url, migration_url) do
    runtime = URI.parse(database_url)
    maintenance = URI.parse(migration_url)
    connection_fields = [:scheme, :host, :port, :path, :query, :fragment]

    if Map.take(runtime, connection_fields) != Map.take(maintenance, connection_fields) do
      raise ArgumentError,
            "BACKFILL_MIGRATION_DATABASE_URL must match DATABASE_URL except for its username and password"
    end

    migration_url
  end

  @doc "Uses the existing application-role password for legacy owner-URL deployments."
  def server_database_url(database_url, password) when password in [nil, ""], do: database_url

  def server_database_url(database_url, password) do
    uri = URI.parse(database_url)
    userinfo = "backfill_app:" <> URI.encode(password, &URI.char_unreserved?/1)
    URI.to_string(%{uri | userinfo: userinfo})
  end

  @doc "Accepts HTTPS origins and HTTP loopback origins without credentials, paths or wildcards."
  def public_url!(value) do
    with {:ok, uri} <- URI.new(value),
         true <- valid_origin?(uri) do
      %{uri | path: nil}
    else
      _ ->
        raise ArgumentError,
              "BACKFILL_PUBLIC_URL must be an HTTPS origin or HTTP loopback origin, without a path or credentials"
    end
  end

  defp valid_origin?(%URI{
         scheme: scheme,
         host: host,
         port: port,
         path: path,
         userinfo: nil,
         query: nil,
         fragment: nil
       })
       when is_binary(host) and host != "" and is_integer(port) and port in 1..65_535 and
              path in [nil, "", "/"] do
    secure? =
      scheme == "https" or
        (scheme == "http" and host in ["localhost", "127.0.0.1", "[::1]", "::1"])

    secure? and not String.contains?(host, "*")
  end

  defp valid_origin?(_uri), do: false
end
