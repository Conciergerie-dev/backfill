# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Dimension.Settings do
  @moduledoc """
  Helpers for reading dimension tracking settings from a tenant.

  Controls whether class/location dimensions are tracked per-transaction
  (header-level only) or per-line (each line item can have its own).
  """

  @defaults %{
    "dimension_tracking" => "per_transaction"
  }

  @doc """
  Returns the merged dimension settings for a tenant,
  filling in defaults for any missing keys.
  """
  def get(tenant) do
    Map.merge(@defaults, tenant.dimension_settings || %{})
  end

  @doc "Returns true if dimension tracking is set to per-line."
  def per_line?(tenant), do: get(tenant)["dimension_tracking"] == "per_line"
end
