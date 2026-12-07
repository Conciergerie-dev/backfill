# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.SanitizeLoggingTest do
  use ExUnit.Case, async: true

  import Plug.Conn
  alias BackfillWeb.Plugs.SanitizeLogging
  require Logger

  test "redacts sensitive headers" do
    conn =
      Plug.Test.conn(:get, "/")
      |> put_req_header("authorization", "Bearer secret")
      |> put_req_header("stripe-signature", "abc")

    SanitizeLogging.call(conn, %{})

    assert Logger.metadata()[:redacted_headers] == %{
             "authorization" => "[REDACTED]",
             "stripe-signature" => "[REDACTED]"
           }
  end

  test "produces empty metadata when no sensitive headers are present" do
    conn = Plug.Test.conn(:get, "/")

    SanitizeLogging.call(conn, %{})

    assert Logger.metadata()[:redacted_headers] == %{}
  end
end
