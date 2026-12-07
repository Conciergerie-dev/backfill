# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.BankAccountsLive.BulkOperationsTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.BankAccountsLive.BulkOperations

  test "bulk selection uses the currently filtered transactions" do
    transactions = [%{id: Ecto.UUID.generate()}, %{id: Ecto.UUID.generate()}]

    socket = %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        transactions: transactions,
        selected_ids: MapSet.new(),
        selected_transaction_id: nil
      }
    }

    {:noreply, selected} = BulkOperations.handle_toggle_select_all(%{}, socket)
    assert selected.assigns.selected_ids == MapSet.new(transactions, & &1.id)
    {:noreply, cleared} = BulkOperations.handle_toggle_select_all(%{}, selected)
    assert cleared.assigns.selected_ids == MapSet.new()
    {:noreply, selected} = BulkOperations.handle_select_all(%{"value" => "on"}, cleared)
    assert selected.assigns.selected_ids == MapSet.new(transactions, & &1.id)
  end

  # ===========================================================================
  # bulk_actions_for_status/1 — pure function tests
  # ===========================================================================

  describe "bulk_actions_for_status/1" do
    test "returns unpost action for posted status" do
      actions = BulkOperations.bulk_actions_for_status(:posted)

      assert length(actions) == 1
      assert hd(actions).event == "bulk_unpost"
      assert hd(actions).dangerous? == true
    end

    test "returns restore action for excluded status" do
      actions = BulkOperations.bulk_actions_for_status(:excluded)

      assert length(actions) == 1
      assert hd(actions).event == "bulk_restore"
    end

    test "returns categorize, post, exclude for pending status" do
      actions = BulkOperations.bulk_actions_for_status(:pending)

      events = Enum.map(actions, & &1.event)
      assert "bulk_categorize" in events
      assert "bulk_post" in events
      assert "bulk_exclude" in events
    end

    test "returns default actions for all status" do
      actions = BulkOperations.bulk_actions_for_status(:all)

      events = Enum.map(actions, & &1.event)
      assert "bulk_categorize" in events
      assert "bulk_post" in events
      assert "bulk_exclude" in events
    end

    test "marks bulk_exclude as dangerous" do
      actions = BulkOperations.bulk_actions_for_status(:pending)
      exclude_action = Enum.find(actions, &(&1.event == "bulk_exclude"))

      assert exclude_action.dangerous? == true
    end

    test "each action has required fields" do
      for status <- [:posted, :excluded, :pending, :all] do
        actions = BulkOperations.bulk_actions_for_status(status)

        for action <- actions do
          assert Map.has_key?(action, :id)
          assert Map.has_key?(action, :label)
          assert Map.has_key?(action, :icon)
          assert Map.has_key?(action, :event)
        end
      end
    end
  end
end
