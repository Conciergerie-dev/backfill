# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Release.ConfigurationTest do
  use ExUnit.Case, async: true
  alias Backfill.Release.Configuration

  test "maintenance credentials cannot redirect startup migrations to another database" do
    database = "ecto://backfill_app:app@db:5432/backfill?ssl=true"
    maintenance = "ecto://owner:maintenance@db:5432/backfill?ssl=true"
    assert Configuration.migration_database_url!(database, nil) == database
    assert Configuration.migration_database_url!(database, "") == database
    assert Configuration.migration_database_url!(database, maintenance) == maintenance

    for url <- [
          "ecto://owner:maintenance@other:5432/backfill?ssl=true",
          "ecto://owner:maintenance@db:5432/other?ssl=true",
          "ecto://owner:maintenance@db:5432/backfill?ssl=false"
        ] do
      assert_raise ArgumentError, ~r/must match DATABASE_URL/, fn ->
        Configuration.migration_database_url!(database, url)
      end
    end
  end

  test "legacy owner URLs use the existing app password without losing connection settings" do
    database = "ecto://owner:maintenance@db:5432/backfill?ssl=true"
    password = "existing:p@ss/word?#%"
    result = Configuration.server_database_url(database, password) |> URI.parse()
    assert result.userinfo == "backfill_app:existing%3Ap%40ss%2Fword%3F%23%25"
    assert result.host == "db"
    assert result.path == "/backfill"
    assert result.query == "ssl=true"
    assert Configuration.server_database_url(database, nil) == database
    assert Configuration.server_database_url(database, "") == database
  end

  test "accepts a single HTTPS origin or local HTTP with an explicit port" do
    assert %{scheme: "http", host: "localhost", port: 4000, path: nil} =
             Configuration.public_url!("http://localhost:4000/")

    assert %{scheme: "https", host: "books.example.org", port: 443} =
             Configuration.public_url!("https://books.example.org")
  end

  test "rejects remote plaintext, wildcard origins and URL components that break callbacks" do
    for url <- [
          "http://books.example.org",
          "https://books example.org",
          "https://*.example.org",
          "books.example.org",
          "https://books.example.org/path",
          "https://user:pass@books.example.org",
          "https://books.example.org?key=x",
          "https://books.example.org#fragment"
        ] do
      assert_raise ArgumentError, fn -> Configuration.public_url!(url) end
    end
  end
end
