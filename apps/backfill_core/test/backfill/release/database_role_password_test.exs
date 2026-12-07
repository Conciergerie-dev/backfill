# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Release.DatabaseRolePasswordTest do
  use ExUnit.Case, async: false

  alias Backfill.Release.DatabaseRolePassword

  @environment_variables ~w(BACKFILL_APP_DATABASE_PASSWORD DATABASE_URL DB_PASSWORD)
  @strong_password "Bf1!" <> String.duplicate("secure-random-destination-", 2)

  setup do
    previous = Map.new(@environment_variables, &{&1, System.get_env(&1)})
    Enum.each(@environment_variables, &System.delete_env/1)

    on_exit(fn ->
      Enum.each(previous, fn
        {key, nil} -> System.delete_env(key)
        {key, value} -> System.put_env(key, value)
      end)
    end)
  end

  test "requires an explicit strong password for a non-local production database" do
    System.put_env("DATABASE_URL", "postgresql://owner:secret@remote.example/backfill")

    assert_raise ArgumentError, ~r/BACKFILL_APP_DATABASE_PASSWORD is required/, fn ->
      DatabaseRolePassword.fetch!(:prod)
    end

    System.put_env("BACKFILL_APP_DATABASE_PASSWORD", "backfill")

    assert_raise ArgumentError, ~r/must be at least 32 bytes/, fn ->
      DatabaseRolePassword.fetch!(:prod)
    end

    System.put_env("BACKFILL_APP_DATABASE_PASSWORD", @strong_password)
    assert DatabaseRolePassword.fetch!(:prod) == @strong_password
  end

  test "production migrations require the application role password even on loopback" do
    System.put_env("DB_PASSWORD", @strong_password)

    for host <- ["localhost", "127.0.0.1", "[::1]"] do
      System.put_env("DATABASE_URL", "postgresql://owner:owner-password@#{host}/backfill")

      assert_raise ArgumentError, ~r/BACKFILL_APP_DATABASE_PASSWORD is required/, fn ->
        DatabaseRolePassword.fetch!(:prod)
      end
    end

    System.put_env("BACKFILL_APP_DATABASE_PASSWORD", @strong_password)
    assert DatabaseRolePassword.fetch!(:prod) == @strong_password
  end

  test "development and test migrations can use their local database password" do
    System.put_env(
      "DATABASE_URL",
      "postgresql://backfill_app:local%21password@localhost/backfill_dev"
    )

    for environment <- [:dev, :test] do
      assert DatabaseRolePassword.fetch!(environment) == "local!password"
    end
  end
end
