# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Release.DatabaseRolePassword do
  @moduledoc false

  @environment_variable "BACKFILL_APP_DATABASE_PASSWORD"

  @doc "Returns the migration-only password for the non-owner application database role."
  def fetch!(environment \\ Application.fetch_env!(:backfill_core, :environment)) do
    case System.get_env(@environment_variable) do
      password when is_binary(password) and password != "" ->
        validate!(password)

      _missing when environment in [:dev, :test] ->
        local_password()

      _missing ->
        raise ArgumentError, """
        #{@environment_variable} is required for production database migrations.
        Generate a dedicated value with at least 32 bytes and upper-, lower-, numeric,
        and special characters.
        """
    end
  end

  @doc "Checks the minimum application-role password contract enforced before migration."
  def valid?(password) when is_binary(password) do
    byte_size(password) >= 32 and
      password =~ ~r/[a-z]/ and
      password =~ ~r/[A-Z]/ and
      password =~ ~r/[0-9]/ and
      password =~ ~r/[^A-Za-z0-9]/
  end

  def valid?(_password), do: false

  defp validate!(password) do
    if valid?(password) do
      password
    else
      raise ArgumentError, """
      #{@environment_variable} must be at least 32 bytes and contain upper-, lower-,
      numeric, and special characters.
      """
    end
  end

  defp local_password do
    database_url_password =
      case System.get_env("DATABASE_URL") do
        database_url when is_binary(database_url) and database_url != "" ->
          database_url |> URI.parse() |> Map.get(:userinfo) |> userinfo_password()

        _missing ->
          nil
      end

    database_url_password || System.get_env("DB_PASSWORD") || "backfill"
  end

  defp userinfo_password(nil), do: nil

  defp userinfo_password(userinfo) do
    case String.split(userinfo, ":", parts: 2) do
      [_username, password] when password != "" -> URI.decode(password)
      _missing -> nil
    end
  end
end
