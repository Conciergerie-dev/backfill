# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.StreamsTest do
  use ExUnit.Case, async: false
  alias Backfill.Connectors.{Registry, Streams}
  alias Backfill.Test.BankConnector

  setup do
    original = Application.get_env(:backfill_core, Registry, [])

    Application.put_env(:backfill_core, Registry, [
      {BankConnector,
       package_digest: String.duplicate("a", 64), source_revision: "stream-fixture"}
    ])

    on_exit(fn -> Application.put_env(:backfill_core, Registry, original) end)
  end

  test "streams come from the native descriptor using stable string keys" do
    streams = Streams.available_streams("native_boundary_bank")
    assert Enum.map(streams, & &1.key) == ["bank_transactions"]
    assert Streams.available_streams(:native_boundary_bank) == streams
    assert Streams.available_streams("shopify") == []
    assert Streams.available_streams("not_a_registered_package") == []
  end
end
