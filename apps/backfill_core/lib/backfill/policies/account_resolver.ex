# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.AccountResolver do
  @moduledoc """
  Shared three-tier account resolution for policy packs.

  For every journal entry line, resolves the GL account via:

  1. **Explicit account_id on the line** — set by connectors or CSV import
  2. **Product/Item catalog lookup** — if the line has a `product_id`,
     look up the Item and use its account for the given role
  3. **Slot default** — fall back to the account_map slot (existing behavior)
  """

  alias Backfill.Resources.Finance.Item

  require Ash.Query

  @account_role_fields %{
    revenue: :revenue_account_id,
    expense: :expense_account_id,
    asset: :asset_account_id,
    cogs: :cogs_account_id
  }

  @doc """
  Resolves the account_id for a journal entry line using the three-tier strategy.

  ## Parameters

    - `line` — map with string or atom keys representing the source line
    - `account_role` — `:revenue | :expense | :asset | :cogs`
    - `slot_account_id` — tier-3 fallback from the account_map slot
    - `opts` — keyword list:
      - `:item_cache` — `%{product_id => %Item{}}` from `load_item_cache/2`
      - `:account_id_key` — override the tier-1 key (default `"account_id"`)

  ## Returns

  The resolved account_id (binary) or `nil` if no tier matched.
  """
  @spec resolve(map(), atom(), String.t() | nil, keyword()) :: String.t() | nil
  def resolve(line, account_role, slot_account_id, opts \\ []) do
    account_id_key = Keyword.get(opts, :account_id_key, "account_id")
    item_cache = Keyword.get(opts, :item_cache, %{})

    # Tier 1: explicit account_id on the line
    case get_line_field(line, account_id_key) do
      id when is_binary(id) and id != "" ->
        id

      _ ->
        # Tier 2: product/item catalog lookup
        case resolve_from_item(line, account_role, item_cache) do
          id when is_binary(id) and id != "" ->
            id

          _ ->
            # Tier 3: slot fallback
            slot_account_id
        end
    end
  end

  @doc """
  Batch-loads Items by product_id for the given tenant.

  Partitions IDs into UUIDs and source_ids and does 1-2 queries total.
  Returns `%{product_id => %Item{}}`.

  Uses `authorize?: false` since this runs inside internal pack code.
  """
  @spec load_item_cache(String.t(), [String.t()]) :: map()
  def load_item_cache(_tenant_id, []), do: %{}

  def load_item_cache(tenant_id, product_ids) do
    product_ids = product_ids |> Enum.reject(&is_nil/1) |> Enum.uniq()
    if product_ids == [], do: %{}, else: do_load_item_cache(tenant_id, product_ids)
  end

  @doc "Returns the captured item cache, falling back to one live batch load for legacy callers."
  @spec cache_for_lines(map(), String.t() | nil, [map()]) :: map()
  def cache_for_lines(config, tenant_id, lines) when is_map(config) and is_list(lines) do
    case Map.fetch(config, :item_cache) do
      {:ok, cache} -> cache
      :error when is_binary(tenant_id) -> load_item_cache(tenant_id, collect_product_ids(lines))
      :error -> %{}
    end
  end

  defp do_load_item_cache(tenant_id, product_ids) do
    {uuids, source_ids} = partition_ids(product_ids)

    uuid_items = load_by_uuids(tenant_id, uuids)
    source_items = load_by_source_ids(tenant_id, source_ids)

    # Build lookup: product_id (as given) => Item
    uuid_map =
      for item <- uuid_items, into: %{} do
        {item.id, item}
      end

    source_map =
      for item <- source_items, into: %{} do
        {item.source_id, item}
      end

    Map.merge(uuid_map, source_map)
  end

  defp load_by_uuids(_tenant_id, []), do: []

  defp load_by_uuids(tenant_id, uuid_list) do
    query = Ash.Query.for_read(Item, :read, %{}, tenant: tenant_id, authorize?: false)
    query = Ash.Query.filter(query, id in ^uuid_list)
    Ash.read!(query)
  end

  defp load_by_source_ids(_tenant_id, []), do: []

  defp load_by_source_ids(tenant_id, source_id_list) do
    query = Ash.Query.for_read(Item, :read, %{}, tenant: tenant_id, authorize?: false)
    query = Ash.Query.filter(query, source_id in ^source_id_list)
    Ash.read!(query)
  end

  defp partition_ids(ids) do
    Enum.split_with(ids, &uuid?/1)
  end

  defp uuid?(id) when is_binary(id) do
    case Ecto.UUID.cast(id) do
      {:ok, _} -> true
      :error -> false
    end
  end

  defp uuid?(_), do: false

  # Resolve from item catalog using the account role
  defp resolve_from_item(line, account_role, item_cache) when map_size(item_cache) > 0 do
    product_id = get_line_field(line, "product_id") || get_line_field(line, "item_id")

    case product_id do
      nil ->
        nil

      id ->
        case Map.get(item_cache, id) do
          nil ->
            nil

          item ->
            field = Map.get(@account_role_fields, account_role)
            if field, do: Map.get(item, field), else: nil
        end
    end
  end

  defp resolve_from_item(_line, _account_role, _empty_cache), do: nil

  # Get field from line map, supporting both atom and string keys
  defp get_line_field(line, key) when is_binary(key) do
    Map.get(line, key) || Map.get(line, String.to_existing_atom(key))
  rescue
    ArgumentError -> Map.get(line, key)
  end

  defp get_line_field(line, key) when is_atom(key) do
    Map.get(line, key) || Map.get(line, to_string(key))
  end

  @doc """
  Extracts product_ids from a list of lines for batch loading.

  Looks for `product_id` or `item_id` on each line.
  """
  @spec collect_product_ids([map()]) :: [String.t()]
  def collect_product_ids(lines) do
    lines
    |> Enum.map(fn line ->
      get_line_field(line, "product_id") || get_line_field(line, "item_id")
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end
end
