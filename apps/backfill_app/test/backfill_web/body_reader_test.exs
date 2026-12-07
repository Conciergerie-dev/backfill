# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.BodyReaderTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.BodyReader

  import Plug.Test

  test "caches raw body when the body fits within the parser limit" do
    conn = conn(:post, "/", "small body")

    assert {:ok, "small body", conn} = BodyReader.read_body(conn, length: 1_000)
    assert conn.assigns.raw_body == "small body"
  end

  test "returns more chunks so Plug.Parsers can enforce its length cap" do
    conn = conn(:post, "/", "abcdef")

    assert {:more, "abc", conn} = BodyReader.read_body(conn, length: 3)
    assert conn.assigns.raw_body == "abc"

    assert {:ok, "def", conn} = BodyReader.read_body(conn, length: 3)
    assert conn.assigns.raw_body == "abcdef"
  end

  test "propagates more without recursively resetting the parser limit" do
    conn = conn(:post, "/", String.duplicate("a", 20))

    assert {:more, chunk, conn} = BodyReader.read_body(conn, length: 8, read_length: 8)
    assert chunk == String.duplicate("a", 8)
    assert conn.assigns.raw_body == String.duplicate("a", 8)
  end
end
