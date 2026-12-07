# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.LineItemsGridTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias BackfillWeb.Components.LineItemsColumns
  alias BackfillWeb.Components.LineItemsGrid

  describe "invoice columns" do
    test "include all native line tax fields" do
      keys =
        LineItemsColumns.invoice_columns()
        |> Enum.map(& &1.key)

      assert "tax_code" in keys
      assert "tax_rate" in keys
      assert "taxable_amount" in keys
      assert "tax_amount" in keys
      assert "tax_status" in keys
      assert "tax_exempt_reason" in keys
    end
  end

  describe "document column specs" do
    test "all non-invoice line-bearing documents expose column builders" do
      builders = [
        :quote_columns,
        :sales_order_columns,
        :sales_receipt_columns,
        :refund_receipt_columns,
        :credit_memo_columns,
        :vendor_bill_columns,
        :vendor_credit_columns,
        :purchase_order_columns,
        :expense_columns
      ]

      for builder <- builders do
        columns = apply(LineItemsColumns, builder, [])
        keys = Enum.map(columns, & &1.key)

        assert "description" in keys
        assert "amount" in keys
        assert "tax_amount" in keys
        assert "taxable_amount" in keys
        assert "tax_status" in keys
      end
    end

    test "purchasing document defaults start with account columns" do
      assert LineItemsColumns.default_visible(:vendor_bill) ==
               ~w(account_id item_id description quantity rate amount)

      assert LineItemsColumns.default_visible(:vendor_credit) ==
               ~w(account_id item_id description quantity rate amount)

      assert LineItemsColumns.default_visible(:purchase_order) ==
               ~w(account_id item_id description quantity rate amount)

      columns =
        LineItemsColumns.vendor_bill_columns(accounts: [%{id: "acc_1", name: "Cost of Goods"}])

      assert List.first(columns).key == "account_id"
      assert List.first(columns).kind == :account_select
    end

    test "toggle_visible reinserts a column at its canonical position" do
      visible = ~w(item_id description quantity rate amount)

      without_desc = LineItemsColumns.toggle_visible(visible, "description", :invoice)
      assert without_desc == ~w(item_id quantity rate amount)

      assert LineItemsColumns.toggle_visible(without_desc, "description", :invoice) == visible

      assert LineItemsColumns.toggle_visible(visible, "sku", :invoice) ==
               ~w(item_id sku description quantity rate amount)

      assert LineItemsColumns.toggle_visible(visible, "dimension_class", :invoice) ==
               ~w(item_id description quantity rate dimension_class amount)

      assert LineItemsColumns.toggle_visible(visible, "not_a_column", :invoice) ==
               visible ++ ["not_a_column"]

      assert LineItemsColumns.toggle_visible(visible, "rate", :invoice) ==
               ~w(item_id description quantity amount)
    end

    test "toggle_visible orders purchasing and expense families from their own specs" do
      assert LineItemsColumns.toggle_visible(~w(item_id amount), "account_id", :vendor_bill) ==
               ~w(account_id item_id amount)

      assert LineItemsColumns.toggle_visible(~w(description amount), "tax_code", :expense) ==
               ~w(description tax_code amount)
    end

    test "expense columns use expense account and direct amount entry" do
      columns =
        LineItemsColumns.expense_columns(accounts: [%{id: "acc_1", name: "Meals"}])

      keys = Enum.map(columns, & &1.key)
      expense_account = Enum.find(columns, &(&1.key == "expense_account_id"))

      assert LineItemsColumns.default_visible(:expense) ==
               ~w(expense_account_id description amount)

      assert "expense_account_id" in keys
      assert expense_account.kind == :account_select
      assert "description" in keys
      assert "amount" in keys
      refute "item_id" in keys
      refute "quantity" in keys
      refute "rate" in keys
      refute "discount_amount" in keys
    end
  end

  describe "grid/1" do
    test "renders editable rows with add-item affordance" do
      html =
        render_component(&LineItemsGrid.grid/1,
          id: "test-grid",
          line_items: [
            %{
              "item_id" => "",
              "description" => "",
              "quantity" => "1",
              "rate" => "",
              "amount" => ""
            }
          ],
          columns: LineItemsColumns.invoice_columns(items: [%{id: "item_1", name: "Widget"}]),
          visible_columns: ~w(item_id description quantity rate amount),
          picker_open: false,
          add_item_label: "Add new item",
          add_item_event: "show_item_panel"
        )

      assert html =~ ~s(id="li-row-0")
      assert html =~ ~s(draggable="true")
      assert html =~ ~s(phx-click="show_item_panel")
      assert html =~ ~s(phx-value-transaction-id="0")
      assert html =~ ~s(title="Add new item")
    end

    test "does not render add-item affordance or draggable rows in read-only mode" do
      html =
        render_component(&LineItemsGrid.grid/1,
          id: "test-grid",
          line_items: [
            %{
              "item_id" => "",
              "description" => "",
              "quantity" => "1",
              "rate" => "",
              "amount" => ""
            }
          ],
          columns: LineItemsColumns.invoice_columns(items: [%{id: "item_1", name: "Widget"}]),
          visible_columns: ~w(item_id description quantity rate amount),
          picker_open: false,
          add_item_label: "Add new item",
          add_item_event: "show_item_panel",
          read_only: true
        )

      assert html =~ ~s(draggable="false")
      refute html =~ ~s(phx-click="show_item_panel")
    end

    test "supports namespaced column picker events" do
      html =
        render_component(&LineItemsGrid.grid/1,
          id: "test-grid",
          line_items: [%{"description" => "Hosting", "amount" => "100.00"}],
          columns: LineItemsColumns.expense_columns(),
          visible_columns: LineItemsColumns.default_visible(:expense),
          picker_open: true,
          toggle_column_event: "toggle_line_column",
          toggle_column_picker_event: "toggle_line_column_picker",
          close_column_picker_event: "close_line_column_picker"
        )

      assert html =~ ~s(phx-click="toggle_line_column_picker")
      assert html =~ ~s(phx-click="toggle_line_column")
      assert html =~ ~s(phx-click-away="close_line_column_picker")
    end

    test "renders expense account cells as searchable account comboboxes" do
      html =
        render_component(&LineItemsGrid.grid/1,
          id: "test-grid",
          line_items: [
            %{"expense_account_id" => "acc_1", "description" => "Lunch", "amount" => "42.00"}
          ],
          columns:
            LineItemsColumns.expense_columns(
              accounts: [
                %{id: "acc_1", name: "6200 Meals", secondary: "Expense"},
                %{id: "acc_2", name: "6210 Travel", secondary: "Expense"}
              ]
            ),
          visible_columns: LineItemsColumns.default_visible(:expense),
          picker_open: false
        )

      assert html =~ ~s(phx-hook="AccountCombobox")
      assert html =~ ~s(name="lines[0][expense_account_id]" value="acc_1")
      assert html =~ ~s(data-role="account-id")
      assert html =~ ~s(data-role="account-name")
      assert html =~ ~s(value="6200 Meals")
      assert html =~ ~s(<datalist id="lines-0-expense_account_id-account-list">)
      refute html =~ ~s(<select)
    end

    test "renders vendor credit account cells as searchable account comboboxes" do
      html =
        render_component(&LineItemsGrid.grid/1,
          id: "test-grid",
          line_items: [
            %{"account_id" => "acc_1", "item_id" => "", "description" => "", "amount" => ""}
          ],
          columns:
            LineItemsColumns.vendor_credit_columns(
              accounts: [%{id: "acc_1", name: "5000 Cost of Goods", secondary: "Expense"}],
              items: []
            ),
          visible_columns: LineItemsColumns.default_visible(:vendor_credit),
          picker_open: false
        )

      assert html =~ ~s(phx-hook="AccountCombobox")
      assert html =~ ~s(name="lines[0][account_id]" value="acc_1")
      assert html =~ ~s(<datalist id="lines-0-account_id-account-list">)
    end

    test "preserves hidden native line state for non-visible columns" do
      html =
        render_component(&LineItemsGrid.grid/1,
          id: "test-grid",
          line_items: [
            %{
              "description" => "Imported service",
              "amount" => "100.00",
              "tax_code" => "CA",
              "tax_amount" => "8.25",
              "dimensions" => %{"class" => "Implementation"},
              "tax_details" => [
                %{
                  "tax_detail_ref" => "state",
                  "tax_amount" => Decimal.new("8.25"),
                  "amount_includes_tax" => false,
                  "metadata" => %{"source" => "import"}
                }
              ]
            }
          ],
          columns: LineItemsColumns.invoice_columns(),
          visible_columns: ~w(description amount),
          picker_open: false
        )

      assert html =~ ~s(type="hidden" name="lines[0][tax_code]" value="CA")
      assert html =~ ~s(type="hidden" name="lines[0][tax_amount]" value="8.25")
      assert html =~ ~s(type="hidden" name="lines[0][dimensions][class]" value="Implementation")

      assert html =~
               ~s(type="hidden" name="lines[0][tax_details][0][tax_detail_ref]" value="state")

      assert html =~ ~s(name="lines[0][tax_details][0][tax_amount]")
      assert html =~ ~s(value="8.25")

      assert html =~
               ~s(type="hidden" name="lines[0][tax_details][0][metadata][source]" value="import")
    end

    test "renders tax fields and persists normalized computed tax amount" do
      html =
        render_component(&LineItemsGrid.grid/1,
          id: "test-grid",
          currency: "USD",
          line_items: [
            %{
              "description" => "Exempt item",
              "amount" => "100.00",
              "tax_rate" => "0.0825",
              "tax_amount" => "8.25",
              "taxable_amount" => "100.00",
              "tax_status" => "exempt",
              "tax_exempt_reason" => "Resale certificate"
            }
          ],
          columns: LineItemsColumns.invoice_columns(),
          visible_columns: ~w(taxable_amount tax_amount tax_status tax_exempt_reason),
          picker_open: false
        )

      assert html =~ ~s(name="lines[0][taxable_amount]")
      assert html =~ ~s(value="100.00")
      assert html =~ ~s(name="lines[0][tax_status]")
      assert html =~ ~s(value="exempt")
      assert html =~ ~s(name="lines[0][tax_exempt_reason]")
      assert html =~ ~s(value="Resale certificate")
      assert html =~ ~s(name="lines[0][tax_amount]" value="0")
      assert html =~ "$0.00"
    end

    test "keeps the delete button out of the tab order with an accessible name" do
      html =
        render_component(&LineItemsGrid.grid/1,
          id: "test-grid",
          line_items: [
            %{"description" => "One", "amount" => "10.00"},
            %{"description" => "Two", "amount" => "20.00"}
          ],
          columns: LineItemsColumns.invoice_columns(),
          visible_columns: ~w(description amount),
          picker_open: false
        )

      assert html =~ ~s(tabindex="-1")
      assert html =~ ~s(aria-label="Delete line 1")
      assert html =~ ~s(aria-label="Delete line 2")
    end

    test "renders toolbar summary, header asterisks, aria labels, and add-line role" do
      html =
        render_component(&LineItemsGrid.grid/1,
          id: "test-grid",
          currency: "USD",
          line_items: [
            %{"description" => "Consulting", "amount" => "100.00"},
            %{"description" => "", "amount" => ""}
          ],
          columns: LineItemsColumns.invoice_columns(),
          visible_columns: ~w(description quantity rate amount),
          picker_open: false
        )

      assert html =~ "1 line · $100.00"
      assert html =~ ~s(title="Required")
      assert html =~ ~s(aria-label="Description, line 1")
      assert html =~ ~s(role="grid")
      assert html =~ ~s(data-role="add-line")
      assert html =~ ~s(title="Drag to reorder")
    end

    test "marks cells with per-line errors" do
      html =
        render_component(&LineItemsGrid.grid/1,
          id: "test-grid",
          line_items: [%{"description" => "Consulting", "amount" => ""}],
          columns: LineItemsColumns.invoice_columns(),
          visible_columns: ~w(description amount),
          picker_open: false,
          line_errors: %{0 => %{"amount" => "Amount is required"}}
        )

      assert html =~ "ring-error"
      assert html =~ ~s(title="Amount is required")
    end

    test "renders the undo banner when a removed line notice is present" do
      html =
        render_component(&LineItemsGrid.grid/1,
          id: "test-grid",
          line_items: [%{"description" => "Consulting", "amount" => "100.00"}],
          columns: LineItemsColumns.invoice_columns(),
          visible_columns: ~w(description amount),
          picker_open: false,
          removed_line_notice: "Line 2 removed",
          undo_remove_event: "undo_remove_line"
        )

      assert html =~ "Line 2 removed"
      assert html =~ ~s(phx-click="undo_remove_line")
      assert html =~ "Undo"
    end

    test "flags hidden columns that still hold data in the column picker" do
      html =
        render_component(&LineItemsGrid.grid/1,
          id: "test-grid",
          line_items: [
            %{"description" => "Imported", "amount" => "100.00", "discount_amount" => "5.00"}
          ],
          columns: LineItemsColumns.invoice_columns(),
          visible_columns: ~w(description amount),
          picker_open: true
        )

      assert html =~ "has data"
    end

    test "dimension selects display values from the nested dimensions map" do
      html =
        render_component(&LineItemsGrid.grid/1,
          id: "test-grid",
          line_items: [
            %{
              "description" => "Consulting",
              "amount" => "100.00",
              "dimensions" => %{"class" => "Implementation"}
            }
          ],
          columns:
            LineItemsColumns.invoice_columns(
              classes: [%{id: "class_1", name: "Implementation"}],
              include_class: true
            ),
          visible_columns: ~w(description dimension_class amount),
          picker_open: false
        )

      assert html =~ ~s(value="Implementation" selected)
    end

    test "labels computed tax cells backed by detail rows" do
      html =
        render_component(&LineItemsGrid.grid/1,
          id: "test-grid",
          currency: "USD",
          line_items: [
            %{
              "description" => "Detailed tax item",
              "amount" => "100.00",
              "tax_status" => "taxable",
              "tax_details" => [
                %{"tax_detail_ref" => "state", "tax_amount" => "7.25"},
                %{"tax_detail_ref" => "district", "tax_amount" => "1.00"}
              ]
            }
          ],
          columns: LineItemsColumns.invoice_columns(),
          visible_columns: ~w(tax_amount),
          picker_open: false
        )

      assert html =~ ~s(title="$8.25 from 2 tax details")
      assert html =~ ~s(name="lines[0][tax_amount]" value="8.25")
    end
  end
end
