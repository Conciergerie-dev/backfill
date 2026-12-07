# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Assistant.EventStreamTest do
  use ExUnit.Case, async: true
  alias Backfill.Assistant.EventStream

  test "text arrives before completion across fragmented UTF-8 and SSE boundaries" do
    owner = self()
    emit = fn event -> send(owner, event) end

    start =
      event(%{type: "content_block_start", index: 0, content_block: %{type: "text", text: ""}})

    text =
      event(%{type: "content_block_delta", index: 0, delta: %{type: "text_delta", text: "Café"}})

    wire = start <> text

    state =
      for <<byte <- wire>>, reduce: %EventStream{} do
        state ->
          assert {:ok, state} = EventStream.feed(state, <<byte>>, emit)
          state
      end

    assert_received {:text, "Café"}
    assert {:error, :interrupted_stream} = EventStream.finish(state)

    assert {:ok, state} =
             EventStream.feed(
               state,
               event(%{type: "content_block_stop", index: 0}) <> event(%{type: "message_stop"}),
               emit
             )

    assert {:ok, %{text: "Café"}} = EventStream.finish(state)
  end

  test "assembles complete tool arguments without emitting executable fragments" do
    wire =
      event(%{
        type: "content_block_start",
        index: 1,
        content_block: %{type: "tool_use", id: "t1", name: "draft_journal_entry", input: %{}}
      }) <>
        event(%{
          type: "content_block_delta",
          index: 1,
          delta: %{type: "input_json_delta", partial_json: "{\"memo\":"}
        }) <>
        event(%{
          type: "content_block_delta",
          index: 1,
          delta: %{type: "input_json_delta", partial_json: "\"Hello\"}"}
        }) <>
        event(%{type: "content_block_stop", index: 1}) <> event(%{type: "message_stop"})

    assert {:ok, state} =
             EventStream.feed(%EventStream{}, wire, fn _ ->
               flunk("tool fragments must not be shown as text")
             end)

    assert {:ok, %{content: [%{"input" => %{"memo" => "Hello"}}]}} = EventStream.finish(state)
  end

  test "errors and oversized frames fail closed" do
    assert {:error, :provider_stream_error} =
             EventStream.feed(%EventStream{}, event(%{type: "error"}), fn _ -> :ok end)

    assert {:error, :stream_too_large} =
             EventStream.feed(%EventStream{}, String.duplicate("x", 2_000_001), fn _ -> :ok end)
  end

  defp event(data), do: "data: " <> Jason.encode!(data) <> "\r\n\r\n"
end
