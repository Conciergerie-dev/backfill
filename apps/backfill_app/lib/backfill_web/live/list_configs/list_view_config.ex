# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ListViewConfig do
  @moduledoc """
  Behaviour module defining the contract for entity-specific list view configurations.

  Each entity (Invoices, Payments, Customers, etc.) implements this behaviour
  to specify its columns, filters, grouping options, sorting, and bulk actions.

  ## Column Definition

      %{
        id: "date",
        label: "Date",
        sortable: true,
        default_visible: true,
        width: "w-32",
        align: :left | :right | :center,
        render: &format_date/1  # Optional render function
      }

  ## Filter Definition

      %{
        type: :select | :date_range | :search | :multi_select,
        key: :status,
        label: "Status",
        options: [{"All", ""}, {"Open", "open"}, ...],
        # For date_range:
        from_key: :date_from,
        to_key: :date_to
      }

  ## Bulk Action Definition

      %{
        id: "mark_paid",
        label: "Mark Paid",
        icon: "hero-check",
        dangerous?: false,
        event: "bulk_mark_paid"  # Optional, defaults to "bulk_action:id"
      }

  ## Usage

      defmodule BackfillWeb.ListConfigs.InvoiceListConfig do
        @behaviour BackfillWeb.ListViewConfig

        @impl true
        def columns do
          [
            %{id: "date", label: "Date", sortable: true, default_visible: true, width: "w-28"},
            %{id: "number", label: "Number", sortable: true, default_visible: true},
            ...
          ]
        end

        @impl true
        def default_visible_columns do
          ["date", "number", "customer", "amount", "status"]
        end

        ...
      end
  """

  @type column_def :: %{
          required(:id) => String.t(),
          required(:label) => String.t(),
          optional(:sortable) => boolean(),
          optional(:default_visible) => boolean(),
          optional(:width) => String.t(),
          optional(:align) => :left | :right | :center,
          optional(:render) => (any() -> String.t())
        }

  @type filter_def :: %{
          required(:type) => :select | :date_range | :search | :multi_select,
          optional(:key) => atom(),
          optional(:label) => String.t(),
          optional(:options) => [{String.t(), String.t()}],
          optional(:from_key) => atom(),
          optional(:to_key) => atom(),
          optional(:placeholder) => String.t(),
          optional(:width) => String.t()
        }

  @type bulk_action_def :: %{
          required(:id) => String.t(),
          required(:label) => String.t(),
          optional(:icon) => String.t(),
          optional(:dangerous?) => boolean(),
          optional(:event) => String.t()
        }

  @type group_option :: {String.t(), String.t()}
  @type sort_option :: {String.t(), String.t()}

  @doc """
  Returns all available column definitions for this entity.
  """
  @callback columns() :: [column_def()]

  @doc """
  Returns the list of column IDs that should be visible by default.
  """
  @callback default_visible_columns() :: [String.t()]

  @doc """
  Returns available grouping options as {label, field} tuples.
  First option should typically be {"None", ""} for no grouping.
  """
  @callback group_options() :: [group_option()]

  @doc """
  Returns available sorting options as {label, field} tuples.
  """
  @callback sort_options() :: [sort_option()]

  @doc """
  Returns the default sort configuration as {field, direction}.
  Direction is :asc or :desc.
  """
  @callback default_sort() :: {String.t(), :asc | :desc}

  @doc """
  Returns filter field definitions for the filter bar.
  """
  @callback filter_config() :: [filter_def()]

  @doc """
  Returns available bulk action definitions.
  """
  @callback bulk_actions() :: [bulk_action_def()]

  # ============================================================================
  # Helper Functions
  # ============================================================================

  @doc """
  Gets visible column definitions from a config module and list of visible IDs.
  """
  def get_visible_columns(config_module, visible_column_ids) do
    config_module.columns()
    |> Enum.filter(fn col -> col.id in visible_column_ids end)
    |> Enum.sort_by(fn col ->
      Enum.find_index(visible_column_ids, &(&1 == col.id)) || 999
    end)
  end

  @doc """
  Parses visible columns from URL parameter.
  Returns default columns if param is nil or empty.
  """
  def parse_visible_columns(config_module, nil), do: config_module.default_visible_columns()
  def parse_visible_columns(config_module, ""), do: config_module.default_visible_columns()

  def parse_visible_columns(_config_module, cols_param) when is_binary(cols_param) do
    String.split(cols_param, ",", trim: true)
  end

  def parse_visible_columns(config_module, _), do: config_module.default_visible_columns()

  @doc """
  Serializes visible columns to URL parameter format.
  """
  def serialize_visible_columns(visible_column_ids) do
    Enum.join(visible_column_ids, ",")
  end

  @doc """
  Parses sort from URL parameter format "field:dir".
  Returns default sort if param is invalid.
  """
  def parse_sort(config_module, nil), do: config_module.default_sort()
  def parse_sort(config_module, ""), do: config_module.default_sort()

  def parse_sort(config_module, sort_param) when is_binary(sort_param) do
    case String.split(sort_param, ":") do
      [field, "asc"] -> {field, :asc}
      [field, "desc"] -> {field, :desc}
      [field] -> {field, :asc}
      _ -> config_module.default_sort()
    end
  end

  def parse_sort(config_module, _), do: config_module.default_sort()

  @doc """
  Serializes sort to URL parameter format.
  """
  def serialize_sort(field, dir) do
    "#{field}:#{dir}"
  end

  @doc """
  Toggles a column's visibility in the list.
  """
  def toggle_column(visible_columns, column_id) do
    if column_id in visible_columns do
      List.delete(visible_columns, column_id)
    else
      visible_columns ++ [column_id]
    end
  end

  @doc """
  Returns all column IDs from a config module.
  """
  def all_column_ids(config_module) do
    config_module.columns()
    |> Enum.map(& &1.id)
  end
end
