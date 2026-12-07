# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.ResourceSpec do
  @moduledoc """
  Compact registry binding for one canonical provenance resource.
  """

  @callback resource_id() :: atom()
  @callback resource() :: module()
  @callback reactor() :: module()
  @callback reactor_entrypoint() :: %{
              required(:step) => atom(),
              required(:module) => module(),
              required(:function) => atom(),
              required(:arguments) => %{
                required(:tenant) => {:input, atom()},
                required(:canonical) => {:input | :result, atom()},
                required(:payload_map) => {:input | :result, atom()}
              }
            }
  @callback document_type() :: String.t()
  @callback event_scope() :: String.t()
  @callback actor_actions() :: [atom()]
  @callback codec() :: module()
  @callback adapter() :: module()
  @callback writer() :: module()
end
