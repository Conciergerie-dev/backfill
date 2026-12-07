# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Helpers.ListPage.UrlStateTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.Helpers.ListPage.UrlState
  alias BackfillWeb.ListConfigs.QuoteListConfig
  alias Plug.Conn.Query

  test "text and date filters round-trip even when their URL names have never been atoms" do
    suffix = System.unique_integer([:positive])
    approval = "approval-#{suffix}"
    from = "from-#{suffix}"
    spec = [approval_status: approval, date_from: {from, :date}]
    params = %{approval => "pending_approval", from => "2026-06-30"}
    socket = UrlState.parse_list_params(%Phoenix.LiveView.Socket{}, params, QuoteListConfig, spec)

    query =
      socket
      |> UrlState.build_list_params(QuoteListConfig, spec)
      |> Query.encode()
      |> Query.decode()

    assert Map.take(query, [approval, from]) == params
  end
end
