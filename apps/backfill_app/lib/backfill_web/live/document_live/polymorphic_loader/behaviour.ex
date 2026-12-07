# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Live.DocumentLive.PolymorphicLoader.Behaviour do
  @moduledoc """
  Behaviour for the PolymorphicLoader, enabling Mox-based testing.
  """

  @callback supported_types() :: list()
  @callback source_systems() :: list(String.t())
  @callback statuses() :: list(String.t())
  @callback get_resource_by_type(type :: String.t()) :: module() | nil
  @callback load_documents(
              tenant :: Backfill.Resources.Tenant.t(),
              type :: String.t(),
              opts :: keyword()
            ) ::
              list(map())
  @callback count_documents(
              tenant :: Backfill.Resources.Tenant.t(),
              type :: String.t(),
              opts :: keyword()
            ) ::
              non_neg_integer()
end
