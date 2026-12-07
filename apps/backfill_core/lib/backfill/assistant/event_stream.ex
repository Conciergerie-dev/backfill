# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Assistant.EventStream do
  @moduledoc "Bounded incremental SSE framing and Claude message assembly."

  @limit 2_000_000
  defstruct buffer: "", blocks: %{}, text: "", done?: false, stop_reason: nil, open_blocks: %{}

  def feed(state, chunk, emit) when is_binary(chunk) do
    buffer = state.buffer <> chunk

    if byte_size(buffer) > @limit do
      {:error, :stream_too_large}
    else
      frames = Regex.split(~r/\r?\n\r?\n/, buffer)
      {pending, complete} = List.pop_at(frames, -1)

      Enum.reduce_while(complete, {:ok, %{state | buffer: pending}}, fn frame, {:ok, acc} ->
        fold_event(acc, frame, emit)
      end)
    end
  end

  defp fold_event(state, frame, emit) do
    case event(state, frame, emit) do
      {:ok, next} -> {:cont, {:ok, next}}
      error -> {:halt, error}
    end
  end

  def finish(%{done?: true, open_blocks: open} = state) when map_size(open) == 0 do
    content = state.blocks |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1))
    {:ok, %{content: content, stop_reason: state.stop_reason, text: state.text}}
  end

  def finish(_state), do: {:error, :interrupted_stream}

  defp event(state, frame, emit) do
    data =
      frame
      |> String.split(~r/\r?\n/)
      |> Enum.filter(&String.starts_with?(&1, "data:"))
      |> Enum.map_join(
        "\n",
        &(&1 |> String.replace_prefix("data:", "") |> String.trim_leading(" "))
      )

    if data == "" do
      {:ok, state}
    else
      with {:ok, event} <- Jason.decode(data), do: apply_event(state, event, emit)
    end
  end

  defp apply_event(
         state,
         %{"type" => "content_block_start", "index" => index, "content_block" => block},
         _emit
       ) do
    if map_size(state.blocks) < 64 do
      {:ok,
       %{
         state
         | blocks: Map.put(state.blocks, index, block),
           open_blocks: Map.put(state.open_blocks, index, true)
       }}
    else
      {:error, :stream_too_large}
    end
  end

  defp apply_event(
         state,
         %{"type" => "content_block_delta", "index" => index, "delta" => delta},
         emit
       ) do
    case {Map.get(state.blocks, index), delta} do
      {%{"type" => "text"} = block, %{"type" => "text_delta", "text" => text}} ->
        if byte_size(state.text) + byte_size(text) > @limit do
          {:error, :stream_too_large}
        else
          emit.({:text, text})
          block = Map.update(block, "text", text, &(&1 <> text))
          {:ok, %{state | text: state.text <> text, blocks: Map.put(state.blocks, index, block)}}
        end

      {%{"type" => "tool_use"} = block, %{"type" => "input_json_delta", "partial_json" => json}} ->
        input = Map.get(block, "partial_json", "") <> json

        if byte_size(input) > @limit do
          {:error, :stream_too_large}
        else
          {:ok,
           %{state | blocks: Map.put(state.blocks, index, Map.put(block, "partial_json", input))}}
        end

      _ ->
        {:ok, state}
    end
  end

  defp apply_event(state, %{"type" => "content_block_stop", "index" => index}, _emit) do
    state = %{state | open_blocks: Map.delete(state.open_blocks, index)}

    case Map.get(state.blocks, index) do
      %{"partial_json" => json} = block ->
        case Jason.decode(json) do
          {:ok, input} when is_map(input) ->
            block = block |> Map.delete("partial_json") |> Map.put("input", input)
            {:ok, %{state | blocks: Map.put(state.blocks, index, block)}}

          _ ->
            {:error, :invalid_tool_input}
        end

      _ ->
        {:ok, state}
    end
  end

  defp apply_event(state, %{"type" => "message_delta", "delta" => delta}, _emit),
    do: {:ok, %{state | stop_reason: delta["stop_reason"]}}

  defp apply_event(state, %{"type" => "message_stop"}, _emit), do: {:ok, %{state | done?: true}}
  defp apply_event(_state, %{"type" => "error"}, _emit), do: {:error, :provider_stream_error}
  defp apply_event(state, _event, _emit), do: {:ok, state}
end
