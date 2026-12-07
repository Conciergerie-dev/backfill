# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.SavedViewsFixtures do
  @moduledoc false

  alias Backfill.Domains.Platform

  def saved_view_fixture(attrs \\ %{}) do
    default_name = "View #{System.unique_integer([:positive])}"

    params =
      attrs
      |> Enum.into(%{})
      |> Map.put_new(:scope, :documents)
      |> Map.put_new(:name, default_name)
      |> Map.put_new(:filters, %{})

    tenant_id = Map.get(params, :tenant_id)

    {:ok, view} = Platform.create_saved_view(params, tenant: tenant_id)
    view
  end
end
