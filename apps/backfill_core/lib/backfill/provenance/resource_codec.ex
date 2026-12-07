# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.ResourceCodec do
  @moduledoc """
  Versioned resource-neutral command/read/write-set codec contract.
  """

  @type classification ::
          {:replayable, map()} | {:conflict_required, String.t()} | {:unsupported, String.t()}

  @callback id() :: String.t()
  @callback retained_versions() :: [pos_integer()]
  @callback replayable_versions() :: [pos_integer()]
  @callback authenticated_versions() :: [pos_integer()]
  @callback version(atom() | nil, map() | nil) :: pos_integer()
  @callback version(atom() | nil, map() | nil, map() | nil) :: pos_integer()
  @callback content_hash_version() :: pos_integer()
  @callback normalize_payload(map()) :: map()
  @callback target_locator!(map()) :: map()
  @callback content_hash(map()) :: String.t()
  @callback build!(map(), map() | nil, keyword()) :: map()
  @callback retry_command!(pos_integer(), map(), map()) :: map()
  @callback classify(map()) :: classification()
  @callback read_set(map(), map() | nil, map()) :: map()
  @callback write_set(map(), map() | nil) :: map()
end
