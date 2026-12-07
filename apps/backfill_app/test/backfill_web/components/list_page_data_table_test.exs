# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.ListPageDataTableTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  defmodule TestTable do
    use Phoenix.Component

    alias BackfillWeb.Components.ListPage.DataTable

    def table(assigns) do
      columns = Map.get(assigns, :columns, [%{id: "name", label: "Name", sortable: true}])

      assigns =
        assigns
        |> assign(:records, Map.get(assigns, :records, [%{id: "row-1", name: "Example row"}]))
        |> assign(:columns, columns)
        |> assign(:show_checkbox, Map.get(assigns, :show_checkbox, false))
        |> assign(:selected_ids, Map.get(assigns, :selected_ids, MapSet.new()))

      ~H"""
      <DataTable.data_table
        id="test-table"
        records={@records}
        columns={@columns}
        selected_ids={@selected_ids}
        show_checkbox={@show_checkbox}
        table_min_width={@table_min_width}
      >
        <:row :let={record}>
          <td class="px-4 py-3">{record.name}</td>
        </:row>
      </DataTable.data_table>
      """
    end
  end

  describe "data_table/1" do
    test "the header reflects selection of visible IDs, not the number of selected IDs" do
      html =
        render_component(&TestTable.table/1,
          show_checkbox: true,
          table_min_width: "min-w-[760px]",
          selected_ids: MapSet.new(["different-row"])
        )

      document = LazyHTML.from_fragment(html)

      assert document
             |> LazyHTML.query("input[aria-label='Select all rows'][checked]")
             |> Enum.count() == 0

      html =
        render_component(&TestTable.table/1,
          show_checkbox: true,
          table_min_width: "min-w-[760px]",
          selected_ids: MapSet.new(["row-1", "different-row"])
        )

      document = LazyHTML.from_fragment(html)

      assert document
             |> LazyHTML.query("input[aria-label='Select all rows'][checked]")
             |> Enum.count() == 1
    end

    test "uses a horizontally scrollable table region with configurable minimum width" do
      html = render_component(&TestTable.table/1, table_min_width: "min-w-[980px]")

      assert html =~ "overflow-auto"
      assert html =~ "pr-6 sm:pr-0"
      assert html =~ "min-w-full"
      assert html =~ "min-w-[980px]"
      assert html =~ ~s(style="width: 100%; min-width: 980px;")
      assert html =~ "Example row"
    end

    test "expands scroll width from configured visible columns" do
      html =
        render_component(&TestTable.table/1,
          table_min_width: "min-w-[320px]",
          columns: [
            %{id: "date", label: "Date", sortable: true, width: "w-28"},
            %{id: "number", label: "Number", sortable: true},
            %{id: "amount", label: "Amount", sortable: true, width: "w-32"}
          ]
        )

      assert html =~ ~s(style="width: 100%; min-width: 464px;")
    end

    test "keeps row loading spinners out of display while rows are idle" do
      html =
        render_component(&TestTable.table/1,
          show_checkbox: true,
          table_min_width: "min-w-[760px]"
        )

      assert html =~ "loading loading-spinner loading-sm"
      assert html =~ "hidden group-[.phx-click-loading]:inline-block"
      refute html =~ "m-auto opacity-0"
    end
  end
end
