# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.InboxKeyboardTest do
  @moduledoc """
  Pure unit tests for InboxKeyboard navigation helpers — select_next,
  select_prev, and handle_inbox_keydown.
  """
  use ExUnit.Case, async: true

  alias BackfillWeb.InboxKeyboard

  @items [%{id: "a"}, %{id: "b"}, %{id: "c"}]

  defp on_select(_socket, id), do: {:selected, id}
  defp on_clear(_socket), do: :cleared

  # ===========================================================================
  # select_next/4
  # ===========================================================================

  describe "select_next/4" do
    test "selects first item when nothing is selected" do
      result = InboxKeyboard.select_next(:socket, @items, nil, &on_select/2)
      assert result == {:selected, "a"}
    end

    test "selects next item in list" do
      result = InboxKeyboard.select_next(:socket, @items, "a", &on_select/2)
      assert result == {:selected, "b"}
    end

    test "stays at last item when already at end" do
      result = InboxKeyboard.select_next(:socket, @items, "c", &on_select/2)
      assert result == :socket
    end

    test "returns socket for empty list when nothing selected" do
      result = InboxKeyboard.select_next(:socket, [], nil, &on_select/2)
      assert result == :socket
    end

    test "returns socket when current_id not found in list" do
      result = InboxKeyboard.select_next(:socket, @items, "unknown", &on_select/2)
      assert result == :socket
    end
  end

  # ===========================================================================
  # select_prev/4
  # ===========================================================================

  describe "select_prev/4" do
    test "returns socket when nothing is selected" do
      result = InboxKeyboard.select_prev(:socket, @items, nil, &on_select/2)
      assert result == :socket
    end

    test "selects previous item in list" do
      result = InboxKeyboard.select_prev(:socket, @items, "c", &on_select/2)
      assert result == {:selected, "b"}
    end

    test "stays at first item when already at beginning" do
      result = InboxKeyboard.select_prev(:socket, @items, "a", &on_select/2)
      assert result == :socket
    end

    test "returns socket when current_id not found in list" do
      result = InboxKeyboard.select_prev(:socket, @items, "unknown", &on_select/2)
      assert result == :socket
    end
  end

  # ===========================================================================
  # handle_inbox_keydown/3
  # ===========================================================================

  defp base_opts(overrides \\ []) do
    Keyword.merge(
      [
        items: @items,
        selected_id: nil,
        on_select: &on_select/2,
        on_clear: &on_clear/1
      ],
      overrides
    )
  end

  describe "handle_inbox_keydown/3" do
    test "ArrowDown selects next item" do
      {:noreply, result} =
        InboxKeyboard.handle_inbox_keydown(:socket, %{"key" => "ArrowDown"}, base_opts())

      assert result == {:selected, "a"}
    end

    test "j selects next item (vim binding)" do
      {:noreply, result} =
        InboxKeyboard.handle_inbox_keydown(:socket, %{"key" => "j"}, base_opts())

      assert result == {:selected, "a"}
    end

    test "ArrowUp selects previous item" do
      {:noreply, result} =
        InboxKeyboard.handle_inbox_keydown(
          :socket,
          %{"key" => "ArrowUp"},
          base_opts(selected_id: "b")
        )

      assert result == {:selected, "a"}
    end

    test "k selects previous item (vim binding)" do
      {:noreply, result} =
        InboxKeyboard.handle_inbox_keydown(
          :socket,
          %{"key" => "k"},
          base_opts(selected_id: "b")
        )

      assert result == {:selected, "a"}
    end

    test "Enter selects first item when nothing is selected" do
      {:noreply, result} =
        InboxKeyboard.handle_inbox_keydown(:socket, %{"key" => "Enter"}, base_opts())

      assert result == {:selected, "a"}
    end

    test "Enter does nothing when item is already selected" do
      {:noreply, result} =
        InboxKeyboard.handle_inbox_keydown(
          :socket,
          %{"key" => "Enter"},
          base_opts(selected_id: "b")
        )

      assert result == :socket
    end

    test "Escape clears selection" do
      {:noreply, result} =
        InboxKeyboard.handle_inbox_keydown(:socket, %{"key" => "Escape"}, base_opts())

      assert result == :cleared
    end

    test "unknown key does nothing" do
      {:noreply, result} =
        InboxKeyboard.handle_inbox_keydown(:socket, %{"key" => "x"}, base_opts())

      assert result == :socket
    end

    test "? toggles shortcuts with custom handler" do
      {:noreply, result} =
        InboxKeyboard.handle_inbox_keydown(
          :socket,
          %{"key" => "?"},
          base_opts(on_toggle_shortcuts: fn _s -> :toggled end)
        )

      assert result == :toggled
    end

    test "Enter does nothing with empty list" do
      {:noreply, result} =
        InboxKeyboard.handle_inbox_keydown(
          :socket,
          %{"key" => "Enter"},
          base_opts(items: [])
        )

      assert result == :socket
    end
  end

  describe "handle_detail_keydown/3" do
    test "ArrowDown selects next item only when an item is already selected" do
      {:noreply, result} =
        InboxKeyboard.handle_detail_keydown(
          :socket,
          %{"key" => "ArrowDown"},
          base_opts(selected_id: "a")
        )

      assert result == {:selected, "b"}
    end

    test "ArrowDown does nothing without an open detail selection" do
      {:noreply, result} =
        InboxKeyboard.handle_detail_keydown(:socket, %{"key" => "ArrowDown"}, base_opts())

      assert result == :socket
    end

    test "ArrowUp selects previous item" do
      {:noreply, result} =
        InboxKeyboard.handle_detail_keydown(
          :socket,
          %{"key" => "ArrowUp"},
          base_opts(selected_id: "b")
        )

      assert result == {:selected, "a"}
    end

    test "Escape clears the detail selection" do
      {:noreply, result} =
        InboxKeyboard.handle_detail_keydown(
          :socket,
          %{"key" => "Escape"},
          base_opts(selected_id: "b")
        )

      assert result == :cleared
    end
  end
end
