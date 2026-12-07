# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.HashTest do
  use ExUnit.Case, async: true

  alias Backfill.Documents.Hash

  test "normalizes atom and string keys to the same digest" do
    atom_keyed = %{amount: 1, metadata: %{event_id: "evt_1", keep: "value"}}
    string_keyed = %{"amount" => 1, "metadata" => %{"event_id" => "evt_2", "keep" => "value"}}

    assert Hash.compute_hash(atom_keyed) == Hash.compute_hash(string_keyed)
  end

  test "treats missing metadata as empty metadata" do
    assert Hash.compute_hash(%{"amount" => 1}) ==
             Hash.compute_hash(%{"amount" => 1, "metadata" => %{}})
  end

  test "falls back to inspecting structs without String.Chars" do
    hash = Hash.compute_hash(%{"values" => MapSet.new([:posted])})

    assert is_binary(hash)
    assert byte_size(hash) == 64
  end
end
