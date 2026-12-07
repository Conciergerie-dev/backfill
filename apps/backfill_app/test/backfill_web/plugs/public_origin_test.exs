# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.PublicOriginTest do
  use ExUnit.Case, async: false
  import Plug.Conn
  import Plug.Test
  alias BackfillWeb.{BrowserApi, Endpoint}
  alias BackfillWeb.Plugs.PublicOrigin

  setup do
    original = Application.fetch_env!(:backfill_app, Endpoint)
    on_exit(fn -> Endpoint.config_change([{Endpoint, original}], []) end)
    %{original: original}
  end

  test "localhost HTTP keeps sessions usable", %{original: config} do
    Endpoint.config_change(
      [{Endpoint, Keyword.put(config, :url, host: "localhost", port: 4000, scheme: "http")}],
      []
    )

    assert BrowserApi.base_url() == "http://localhost:4000"
    refute Endpoint.session_options()[:secure]
    refute PublicOrigin.call(conn(:get, "/login"), []).halted
  end

  test "HTTPS uses secure cookies and redirects to the configured host", %{original: config} do
    Endpoint.config_change(
      [
        {Endpoint,
         Keyword.put(config, :url, host: "books.example.org", port: 443, scheme: "https")}
      ],
      []
    )

    assert BrowserApi.base_url() == "https://books.example.org"
    assert Endpoint.session_options()[:secure]
    redirect = PublicOrigin.call(conn(:get, "/login"), [])
    assert redirect.status == 301
    assert get_resp_header(redirect, "location") == ["https://books.example.org/login"]

    proxied =
      conn(:get, "/login")
      |> put_req_header("x-forwarded-proto", "https")
      |> PublicOrigin.call([])

    refute proxied.halted
    assert proxied.scheme == :https
  end
end
