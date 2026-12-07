# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.RequestLoggingTest do
  use BackfillWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  alias BackfillWeb.Endpoint

  test "canonical and encoded recovery pages do not log their bearer capability", %{conn: conn} do
    token = "SYNTHETIC_RESET_CAPABILITY"
    previous_level = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: previous_level) end)

    log =
      capture_log(fn ->
        assert get(conn, "/reset-password/#{token}").status == 200
        assert get(recycle(conn), "/reset%2Dpassword/#{token}").status == 200
        assert get(recycle(conn), "/%72eset-password/#{token}").status == 200
        assert get(recycle(conn), "/reset-password").status == 200
      end)

    refute log =~ token
    assert log =~ "GET /reset-password"
  end

  test "all current capability route families suppress raw request logging" do
    for path <- [
          "/reset-password/SYNTHETIC_TOKEN",
          "/pay/SYNTHETIC_TOKEN",
          "/pay/SYNTHETIC_TOKEN/checkout",
          "/pay/SYNTHETIC_TOKEN/success",
          "/%70ay/SYNTHETIC_TOKEN",
          "/p%61y/SYNTHETIC_TOKEN/checkout",
          "/%72eset%2dpassword/SYNTHETIC_TOKEN",
          "/downloads/attachments?token=SYNTHETIC_TOKEN",
          "/%64ownloads/attachments?token=SYNTHETIC_TOKEN",
          "/downloads/uploads?token=SYNTHETIC_TOKEN",
          "/downloads/csv_exports/export-id?token=SYNTHETIC_TOKEN",
          "/downloads/pdf_exports/export-id?token=SYNTHETIC_TOKEN",
          "/email/unsubscribe?token=SYNTHETIC_TOKEN",
          "/%65mail/un%73ubscribe?token=SYNTHETIC_TOKEN",
          "/companies/switch/tenant-id?token=SYNTHETIC_TOKEN",
          "/%63ompanies/%73witch/tenant-id?token=SYNTHETIC_TOKEN"
        ] do
      assert Endpoint.log_level(Plug.Test.conn(:get, path)) == false
    end

    assert Endpoint.log_level(Plug.Test.conn(:get, "/reset-password")) == :info
    assert Endpoint.log_level(Plug.Test.conn(:get, "/v1/invoices")) == :info
    assert Endpoint.log_level(Plug.Test.conn(:get, "/%76%31/invoices")) == :info
  end

  test "malformed path encoding suppresses raw logging" do
    for segment <- ["reset%", "reset%2", "reset%ZZpassword"] do
      assert Endpoint.log_level(%Plug.Conn{path_info: [segment, "SYNTHETIC_TOKEN"]}) == false
    end
  end
end
