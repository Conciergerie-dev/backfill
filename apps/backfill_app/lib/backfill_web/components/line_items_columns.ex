# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.LineItemsColumns do
  @moduledoc """
  Column spec builder for the line-items grid.

  Each column is a map with keys:
    :key, :label, :group, :kind, :width, :align?, :required?, :options?

  `:kind` values:
    :item_select — product/service picker (fires `line_item_selected`)
    :account_select — searchable COA picker backed by a hidden account id input
    :select      — native select with `options: [%{id, name}, ...]`
    :text, :number, :currency, :date
    :computed_amount, :computed_tax
  """

  @tax_statuses [
    %{id: "taxable", name: "Taxable"},
    %{id: "exempt", name: "Exempt"},
    %{id: "zero_rated", name: "Zero-rated"},
    %{id: "reverse_charge", name: "Reverse charge"},
    %{id: "not_applicable", name: "N/A"}
  ]

  @purchasing_types [:vendor_bill, :vendor_credit, :purchase_order]

  def default_visible(:invoice) do
    ~w(item_id description quantity rate amount)
  end

  def default_visible(:expense), do: ~w(expense_account_id description amount)

  def default_visible(type) when type in @purchasing_types do
    ~w(account_id item_id description quantity rate amount)
  end

  def default_visible(_), do: default_visible(:invoice)

  @doc """
  Toggle a column key in the visible list, reinserting at its canonical spec
  position instead of appending — so hiding and re-showing a column doesn't
  move it to the end of the grid.

  `family` is a document family atom (`:invoice`, `:expense`, or any
  purchasing type) or an explicit ordered list of column keys.
  """
  def toggle_visible(visible, key, family) when is_atom(family) do
    toggle_visible(visible, key, column_order(family))
  end

  def toggle_visible(visible, key, order) when is_list(order) do
    if key in visible do
      Enum.reject(visible, &(&1 == key))
    else
      List.insert_at(visible, ordered_insert_index(visible, key, order), key)
    end
  end

  defp ordered_insert_index(visible, key, order) do
    case Enum.find_index(order, &(&1 == key)) do
      nil ->
        length(visible)

      position ->
        visible
        |> Enum.find_index(fn shown ->
          shown_position = Enum.find_index(order, &(&1 == shown))
          is_integer(shown_position) and shown_position > position
        end)
        |> Kernel.||(length(visible))
    end
  end

  @doc """
  Canonical ordered column keys for a document family, including optional
  dimension columns. Derived from the column spec builders so it can't drift.
  """
  def column_order(:expense) do
    expense_columns(include_class: true, include_location: true) |> Enum.map(& &1.key)
  end

  def column_order(type) when type in @purchasing_types do
    purchasing_columns(include_class: true, include_location: true) |> Enum.map(& &1.key)
  end

  def column_order(_invoice_family) do
    invoice_columns(include_class: true, include_location: true) |> Enum.map(& &1.key)
  end

  def editor_columns(builder, per_line?, opts) do
    builder.(
      Keyword.merge(opts,
        include_class: per_line? and opts[:classes] != [],
        include_location: per_line? and opts[:locations] != []
      )
    )
  end

  @doc """
  Build the full column list for an invoice form.

  Options:
    :items            — list of %{id, name, sku} product items
    :classes          — list of %{id, name} class dimensions
    :locations        — list of %{id, name} location dimensions
    :include_class    — boolean (default false)
    :include_location — boolean (default false)
  """
  def invoice_columns(opts \\ []) do
    items = opts[:items] || []
    classes = opts[:classes] || []
    locations = opts[:locations] || []

    base = [
      %{
        key: "item_id",
        label: "Product/Service",
        group: "Basics",
        kind: :item_select,
        width: 220,
        required: true,
        options: option_maps(items)
      },
      %{
        key: "sku",
        label: "SKU",
        group: "Basics",
        kind: :text,
        width: 120
      },
      %{
        key: "description",
        label: "Description",
        group: "Basics",
        kind: :text,
        width: 260,
        flex?: true,
        placeholder: "Description…"
      },
      %{
        key: "quantity",
        label: "Qty",
        group: "Basics",
        kind: :number,
        width: 80,
        align: :right,
        required: true,
        placeholder: "1"
      },
      %{
        key: "rate",
        label: "Rate",
        group: "Pricing",
        kind: :currency,
        width: 110,
        align: :right,
        required: true
      },
      %{
        key: "discount_amount",
        label: "Discount",
        group: "Pricing",
        kind: :currency,
        width: 110,
        align: :right
      },
      %{
        key: "tax_code",
        label: "Tax code",
        group: "Tax",
        kind: :text,
        width: 130
      },
      %{
        key: "tax_rate",
        label: "Tax rate",
        group: "Tax",
        kind: :number,
        width: 100,
        align: :right,
        placeholder: "0.0825"
      },
      %{
        key: "taxable_amount",
        label: "Taxable amount",
        group: "Tax",
        kind: :currency,
        width: 130,
        align: :right
      },
      %{
        key: "tax_amount",
        label: "Tax amount",
        group: "Tax",
        kind: :computed_tax,
        width: 110,
        align: :right
      },
      %{
        key: "tax_status",
        label: "Status",
        group: "Tax",
        kind: :select,
        width: 130,
        options: @tax_statuses
      },
      %{
        key: "tax_exempt_reason",
        label: "Exempt reason",
        group: "Tax",
        kind: :text,
        width: 180,
        placeholder: "Reason…"
      }
    ]

    dim =
      []
      |> maybe_add_dim(opts[:include_class] || classes != [], %{
        key: "dimension_class",
        label: "Class",
        group: "Accounting",
        kind: :select,
        width: 140,
        options: Enum.map(classes, &%{id: &1.name, name: &1.name})
      })
      |> maybe_add_dim(opts[:include_location] || locations != [], %{
        key: "dimension_location",
        label: "Location",
        group: "Accounting",
        kind: :select,
        width: 140,
        options: Enum.map(locations, &%{id: &1.name, name: &1.name})
      })

    tail = [
      %{
        key: "amount",
        label: "Amount",
        group: "Totals",
        kind: :currency,
        width: 130,
        align: :right,
        required: true
      }
    ]

    base ++ dim ++ tail
  end

  def quote_columns(opts \\ []), do: invoice_columns(opts)
  def sales_order_columns(opts \\ []), do: invoice_columns(opts)
  def sales_receipt_columns(opts \\ []), do: invoice_columns(opts)
  def refund_receipt_columns(opts \\ []), do: invoice_columns(opts)
  def credit_memo_columns(opts \\ []), do: invoice_columns(opts)

  def vendor_bill_columns(opts \\ []), do: purchasing_columns(opts)
  def vendor_credit_columns(opts \\ []), do: purchasing_columns(opts)
  def purchase_order_columns(opts \\ []), do: purchasing_columns(opts)

  def expense_columns(opts \\ []) do
    accounts = opts[:accounts] || opts[:expense_accounts] || []
    classes = opts[:classes] || []
    locations = opts[:locations] || []

    base = [
      %{
        key: "expense_account_id",
        label: "Expense Account",
        group: "Accounting",
        kind: :account_select,
        width: 240,
        required: true,
        options: option_maps(accounts)
      },
      %{
        key: "description",
        label: "Description",
        group: "Basics",
        kind: :text,
        width: 280,
        flex?: true,
        placeholder: "Description..."
      },
      %{
        key: "tax_code",
        label: "Tax code",
        group: "Tax",
        kind: :text,
        width: 130
      },
      %{
        key: "tax_rate",
        label: "Tax rate",
        group: "Tax",
        kind: :number,
        width: 100,
        align: :right,
        placeholder: "0.0825"
      },
      %{
        key: "taxable_amount",
        label: "Taxable amount",
        group: "Tax",
        kind: :currency,
        width: 130,
        align: :right
      },
      %{
        key: "tax_amount",
        label: "Tax amount",
        group: "Tax",
        kind: :computed_tax,
        width: 110,
        align: :right
      },
      %{
        key: "tax_status",
        label: "Status",
        group: "Tax",
        kind: :select,
        width: 130,
        options: @tax_statuses
      },
      %{
        key: "tax_exempt_reason",
        label: "Exempt reason",
        group: "Tax",
        kind: :text,
        width: 180,
        placeholder: "Reason..."
      }
    ]

    dim =
      []
      |> maybe_add_dim(opts[:include_class] || classes != [], %{
        key: "dimension_class",
        label: "Class",
        group: "Accounting",
        kind: :select,
        width: 140,
        options: Enum.map(classes, &%{id: &1.name, name: &1.name})
      })
      |> maybe_add_dim(opts[:include_location] || locations != [], %{
        key: "dimension_location",
        label: "Location",
        group: "Accounting",
        kind: :select,
        width: 140,
        options: Enum.map(locations, &%{id: &1.name, name: &1.name})
      })

    tail = [
      %{
        key: "amount",
        label: "Amount",
        group: "Totals",
        kind: :currency,
        width: 130,
        align: :right,
        required: true
      }
    ]

    base ++ dim ++ tail
  end

  defp purchasing_columns(opts) do
    accounts = opts[:accounts] || []

    [
      %{
        key: "account_id",
        label: "Account",
        group: "Accounting",
        kind: :account_select,
        width: 240,
        required: true,
        options: option_maps(accounts)
      }
      | invoice_columns(opts)
    ]
  end

  defp option_maps(options) do
    Enum.map(options, fn option ->
      id = Map.get(option, :id) || Map.get(option, "id")
      name = Map.get(option, :name) || Map.get(option, "name") || id
      secondary = Map.get(option, :secondary) || Map.get(option, "secondary")
      full_name = Map.get(option, :full_name) || Map.get(option, "full_name")

      %{
        id: id,
        name: name,
        secondary: secondary,
        full_name: full_name,
        label: secondary || full_name
      }
    end)
  end

  defp maybe_add_dim(cols, false, _col), do: cols
  defp maybe_add_dim(cols, true, col), do: cols ++ [col]
end
