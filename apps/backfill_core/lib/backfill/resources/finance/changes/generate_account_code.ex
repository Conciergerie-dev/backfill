# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.Changes.GenerateAccountCode do
  @moduledoc """
  Auto-generates account codes if not provided.

  QBO-style ranges:
  - Assets: 1000-1999
  - Liabilities: 2000-2999
  - Equity: 3000-3999
  - Revenue/Income: 4000-4999
  - COGS: 5000-5999
  - Expenses: 6000-6999

  For sub-accounts, codes are generated as parent_code + increment.
  """
  use Ash.Resource.Change

  require Ash.Query

  @default_ranges %{
    "asset" => 1000,
    "liability" => 2000,
    "equity" => 3000,
    "revenue" => 4000,
    "cogs" => 5000,
    "expense" => 6000
  }

  @impl true
  def change(changeset, _opts, _context) do
    # Only generate if code is not provided
    code = Ash.Changeset.get_attribute(changeset, :code)
    source_system = Ash.Changeset.get_attribute(changeset, :source_system)

    # Skip auto-generation if:
    # 1. Code is already provided
    # 2. Source is csv_upload (those accounts don't need generated codes)
    if code || source_system == "csv_upload" do
      changeset
    else
      Ash.Changeset.before_action(changeset, &generate_code/1)
    end
  end

  defp generate_code(changeset) do
    tenant_id = Ash.Changeset.get_attribute(changeset, :tenant_id)
    type = Ash.Changeset.get_attribute(changeset, :type)
    sub_type = Ash.Changeset.get_attribute(changeset, :sub_type)
    parent_id = Ash.Changeset.get_attribute(changeset, :parent_account_id)

    code = generate_next_code(tenant_id, type, sub_type, parent_id)
    Ash.Changeset.force_change_attribute(changeset, :code, code)
  end

  defp generate_next_code(tenant_id, type, sub_type, nil) do
    # Top-level account: find next available in type range
    range_key = get_range_key(type, sub_type)

    base =
      Map.get(@default_ranges, range_key) || Map.get(@default_ranges, type, 9000)

    existing_codes = get_existing_codes(tenant_id, type, sub_type)

    find_next_available(base, existing_codes)
  end

  defp generate_next_code(tenant_id, type, sub_type, parent_id) do
    # Sub-account: use parent code as base
    parent = get_parent_account(tenant_id, parent_id)

    if parent do
      case parse_code(parent.code) do
        nil ->
          # Non-numeric or nil parent code: fall back to type-based range
          generate_next_code(tenant_id, type, sub_type, nil)

        parent_code ->
          existing_codes = get_sibling_codes(tenant_id, parent_id)

          # Sub-accounts start at parent + 10, increment by 10
          base = div(parent_code, 100) * 100 + 10
          find_next_available_sub(base, existing_codes, parent_code)
      end
    else
      # Parent not found: fall back to type-based range
      generate_next_code(tenant_id, type, sub_type, nil)
    end
  end

  # Determine which range key to use based on type and sub_type
  defp get_range_key("expense", "cogs"), do: "cogs"
  defp get_range_key(type, _sub_type), do: type

  defp get_existing_codes(tenant_id, type, sub_type) do
    base_query =
      Backfill.Resources.Finance.Account
      |> Ash.Query.filter(not is_nil(code))
      |> Ash.Query.set_tenant(tenant_id)

    query =
      if is_nil(type) do
        Ash.Query.filter(base_query, is_nil(type))
      else
        Ash.Query.filter(base_query, type == ^type)
      end

    # For COGS, only look at COGS accounts; for other expenses, exclude COGS
    query =
      case {type, sub_type} do
        {"expense", "cogs"} -> Ash.Query.filter(query, sub_type == "cogs")
        {"expense", _} -> Ash.Query.filter(query, sub_type != "cogs" or is_nil(sub_type))
        _ -> query
      end

    query
    |> Ash.read!()
    |> Enum.map(& &1.code)
    |> Enum.map(&parse_code/1)
    |> Enum.reject(&is_nil/1)
    |> MapSet.new()
  end

  defp get_sibling_codes(tenant_id, parent_id) do
    Backfill.Resources.Finance.Account
    |> Ash.Query.filter(parent_account_id == ^parent_id and not is_nil(code))
    |> Ash.Query.set_tenant(tenant_id)
    |> Ash.read!()
    |> Enum.map(& &1.code)
    |> Enum.map(&parse_code/1)
    |> Enum.reject(&is_nil/1)
    |> MapSet.new()
  end

  defp get_parent_account(tenant_id, parent_id) do
    Backfill.Resources.Finance.Account
    |> Ash.Query.filter(id == ^parent_id)
    |> Ash.Query.set_tenant(tenant_id)
    |> Ash.read_one!()
  end

  defp find_next_available(base, existing_codes) do
    # Try base, base+100, base+200, etc.
    Stream.iterate(base, &(&1 + 100))
    |> Enum.find(fn code -> code not in existing_codes end)
    |> Integer.to_string()
  end

  defp find_next_available_sub(base, existing_codes, parent_code) do
    # Try base, base+10, base+20, etc. but stay within parent's range
    max_code = (div(parent_code, 1000) + 1) * 1000

    Stream.iterate(base, &(&1 + 10))
    |> Enum.take_while(&(&1 < max_code))
    |> Enum.find(fn code -> code not in existing_codes end)
    |> case do
      nil -> "#{parent_code}_#{:erlang.unique_integer([:positive])}"
      code -> Integer.to_string(code)
    end
  end

  defp parse_code(code) when is_binary(code) do
    case Integer.parse(code) do
      {num, ""} -> num
      _ -> nil
    end
  end

  defp parse_code(_), do: nil
end
