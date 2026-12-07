# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.CustomerResolver do
  @moduledoc """
  Shared resolver for customer_id fields across finance resources.

  Handles three cases:
  - nil/empty string → nil
  - Valid UUID → passthrough
  - String → lookup Customer by name or source_id
  """

  alias Backfill.Resources.Finance.Lookups

  @doc """
  Resolves a raw customer_id value to a UUID.

  Returns nil for nil/empty, passes through UUIDs, or looks up
  the customer by name or source_id within the given tenant.
  """
  def resolve_customer_id(_tenant_id, nil), do: nil
  def resolve_customer_id(_tenant_id, ""), do: nil

  def resolve_customer_id(tenant_id, customer_id) when is_binary(customer_id) do
    if Lookups.uuid?(customer_id) do
      customer_id
    else
      Lookups.find_customer(tenant_id, customer_id)
    end
  end

  def resolve_customer_id(_tenant_id, customer_id), do: customer_id
end
