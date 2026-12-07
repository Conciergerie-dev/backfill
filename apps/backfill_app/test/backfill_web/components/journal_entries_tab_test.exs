# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.JournalEntriesTabTest do
  use BackfillWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias BackfillWeb.Components.JournalEntriesTab

  describe "render/1" do
    test "renders empty state when no entries" do
      html = render_component(&JournalEntriesTab.render/1, entries: [])

      assert html =~ "No journal entries yet"
    end

    test "renders journal entry with lines" do
      entries = [
        %{
          id: "550e8400-e29b-41d4-a716-446655440000",
          status: :posted,
          functional_currency: "USD",
          entry_date: ~D[2025-01-22],
          reverses_entry_id: nil,
          inserted_at: ~U[2025-01-22 10:00:00Z],
          lines: [
            %{
              account: %{name: "Cash", code: "1000"},
              account_code: "1000",
              debit_amount: Decimal.new("100.00"),
              credit_amount: nil,
              functional_debit_amount: Decimal.new("100.00"),
              functional_credit_amount: nil
            },
            %{
              account: %{name: "Revenue", code: "4000"},
              account_code: "4000",
              debit_amount: nil,
              credit_amount: Decimal.new("100.00"),
              functional_debit_amount: nil,
              functional_credit_amount: Decimal.new("100.00")
            }
          ]
        }
      ]

      html = render_component(&JournalEntriesTab.render/1, entries: entries)

      assert html =~ "Posted"
      assert html =~ "JE-550e8400"
      assert html =~ "Jan 22, 2025"
      assert html =~ "Cash"
      assert html =~ "Revenue"
      assert html =~ "$100.00"
    end

    test "renders draft status correctly" do
      entries = [
        %{
          id: "test-id",
          status: :draft,
          functional_currency: "USD",
          entry_date: ~D[2025-01-22],
          reverses_entry_id: nil,
          inserted_at: ~U[2025-01-22 10:00:00Z],
          lines: []
        }
      ]

      html = render_component(&JournalEntriesTab.render/1, entries: entries)
      assert html =~ "Draft"
    end

    test "handles entries without lines" do
      entries = [
        %{
          id: "test-id",
          status: :posted,
          functional_currency: "USD",
          entry_date: ~D[2025-01-22],
          reverses_entry_id: nil,
          inserted_at: ~U[2025-01-22 10:00:00Z],
          lines: nil
        }
      ]

      html = render_component(&JournalEntriesTab.render/1, entries: entries)
      assert html =~ "JE-test-id"
    end
  end
end
