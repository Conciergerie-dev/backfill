# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: Apache-2.0

defmodule Backfill.Connectors.Contract do
  @moduledoc """
  Native import connector contract, major version 1 (initial qualification).

  Connector packages are trusted release dependencies, not sandboxed tenant code.
  They fetch source data and return canonical items; the host owns persistence,
  source identity, retries and checkpoint commits. No callback may persist imported
  documents directly. Settings, checkpoints, source records and payloads use
  JSON-compatible values inside the public result structs. Credentials remain
  behind the host-provided HTTP function.

  `prepare_stream/2` runs before the host reads the partition checkpoint. Its
  mapping context is merged with page context and passed to `normalize/3`.
  Ordered items may reference records imported earlier in the page or an earlier
  run. The host advances a checkpoint only after durable outcomes for the page.

  Skips may include a JSON evidence map of at most 16 KiB, persisted under the
  outcome's `sourceEvidence`. Include provider source IDs and document types when
  available; never include credentials or raw provider bodies. The original
  `{:skip, reason}` result remains supported. Reasons use lowercase identifiers.
  """

  alias Backfill.Connectors.{
    Context,
    Descriptor,
    Error,
    Item,
    Page,
    PreparedStream,
    Stream
  }

  @callback descriptor() :: Descriptor.t()
  @callback validate_settings(map()) :: :ok | {:error, Error.t()}
  @callback test_connection(Context.t()) :: {:ok, map()} | {:error, Error.t()}
  @callback discover_options(Context.t(), String.t(), map()) ::
              {:ok, [%{id: String.t(), label: String.t()}]} | {:error, Error.t()}
  @callback prepare_stream(Context.t(), Stream.t()) ::
              {:ok, PreparedStream.t()} | {:error, Error.t()}
  @callback fetch_page(Context.t(), Stream.t(), PreparedStream.t(), term()) ::
              {:ok, Page.t()} | {:error, Error.t()}
  @callback normalize(map(), map(), map()) ::
              {:ok, [Item.t()]}
              | {:skip, String.t()}
              | {:skip, String.t(), map()}
              | {:error, Error.t()}

  @optional_callbacks validate_settings: 1, discover_options: 3
end
