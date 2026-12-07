# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.OpenAPI do
  @moduledoc """
  Compile-time OpenAPI 3.1 spec generator.

  Produces the full spec from data contracts via `Backfill.OpenAPI.RouteRegistry`.
  The spec is pre-computed as a module attribute and encoded to JSON at compile time,
  so `spec_json/0` has zero runtime cost.
  """

  @spec_map Backfill.OpenAPI.Builder.build_spec()
  @spec_json Jason.encode!(@spec_map)

  @doc "Returns the OpenAPI spec as a map."
  @spec spec() :: map()
  def spec, do: @spec_map

  @doc "Returns the OpenAPI spec as a pre-encoded JSON string."
  @spec spec_json() :: String.t()
  def spec_json, do: @spec_json
end
