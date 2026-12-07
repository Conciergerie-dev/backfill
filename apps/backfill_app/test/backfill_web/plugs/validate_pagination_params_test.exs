# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.ValidatePaginationParamsTest do
  use BackfillWeb.ConnCase, async: true

  alias BackfillWeb.Plugs.ValidatePaginationParams

  defp call(query) do
    build_conn(:get, "/v1/invoices?" <> query)
    |> ValidatePaginationParams.call([])
  end

  test "passes through when pagination params are absent" do
    refute call("").halted
  end

  test "passes through valid limit and page" do
    refute call("limit=100&page=3").halted
  end

  test "allows limit at the cap" do
    refute call("limit=1000").halted
  end

  test "rejects a limit above the cap" do
    conn = call("limit=5000")

    assert conn.halted
    assert conn.status == 422

    assert %{"code" => "validation_error", "details" => %{"limit" => message}} =
             Jason.decode!(conn.resp_body)

    assert message =~ "less than or equal to 1000"
  end

  test "rejects a non-integer limit" do
    conn = call("limit=abc")

    assert conn.halted
    assert conn.status == 422
  end

  test "rejects a zero or negative limit" do
    assert call("limit=0").halted
    assert call("limit=-5").halted
  end

  test "rejects a non-integer page" do
    conn = call("page=abc")

    assert conn.halted
    assert conn.status == 422
  end
end
