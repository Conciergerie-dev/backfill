# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: Apache-2.0

defmodule Backfill.Connectors.Descriptor do
  @moduledoc """
  Declarative connector metadata validated before registration.

  `auth` is `:none` or `:api_token`; OAuth and webhooks are not supported by this
  first contract. `auth_header` says how the host sends the token in
  `Authorization`: `:bearer` prefixes it with "Bearer ", `:raw` sends it alone.
  `http_origins` contains exact HTTPS origins (no paths or wildcards).
  Settings use an object JSON Schema with local references only. API credentials
  are declared separately in `secret_names`, never as settings defaults.

  `currency_capabilities` uses the host's documented currency/source-unit declaration.
  Canonical amounts remain exact major-unit decimals, even when provider amounts
  use minor units. The package version never forms part of financial source IDs.
  """

  alias Backfill.Connectors.Stream

  @enforce_keys [
    :key,
    :name,
    :provider,
    :package,
    :version,
    :host_requirement,
    :currency_capabilities
  ]
  defstruct [
    :key,
    :name,
    :provider,
    :package,
    :version,
    :host_requirement,
    :currency_capabilities,
    contract_version: 1,
    settings_schema: %{"type" => "object", "properties" => %{}, "additionalProperties" => false},
    auth: :none,
    auth_header: :bearer,
    secret_names: [],
    http_origins: [],
    canonical_types: [],
    streams: [],
    capabilities: [:poll]
  ]

  @type t :: %__MODULE__{
          key: String.t(),
          name: String.t(),
          provider: String.t(),
          package: String.t(),
          version: String.t(),
          host_requirement: String.t(),
          currency_capabilities: map(),
          contract_version: pos_integer(),
          settings_schema: map(),
          auth: :none | :api_token,
          auth_header: :bearer | :raw,
          secret_names: [String.t()],
          http_origins: [String.t()],
          canonical_types: [String.t()],
          streams: [Stream.t()],
          capabilities: [:poll | :discover_options]
        }
end
