# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: Apache-2.0

defmodule Backfill.Connectors.Item do
  @moduledoc """
  Canonical import request, without persistence or authoritative host identity.

  The host stamps tenant, connection, provider and run identity. `references` maps
  a top-level payload field to `{document_type, source_id}`, for example
  `%{"bank_account_id" => {"bank_account", "credit-123"}}`. The host resolves
  these to durable UUIDs; unresolved dependencies cannot advance a checkpoint.
  Items are processed in their returned order. GL references always use account
  UUIDs, never optional account codes.

  Canonical monetary fields use decimal strings or integers in major units;
  binary floating point amounts are rejected. Payload `metadata` is stored under
  `metadata.nativeMetadata`, and `evidence` under `metadata.nativeEvidence`, so
  neither can overwrite bookkeeping metadata. Both contain sanitized provider
  information only, without credentials.
  """

  @enforce_keys [:document_type, :source_id, :payload]
  defstruct [:document_type, :source_id, :payload, references: %{}, evidence: %{}]

  @type t :: %__MODULE__{
          document_type: String.t(),
          source_id: String.t(),
          payload: map(),
          references: %{optional(String.t()) => {String.t(), String.t()}},
          evidence: map()
        }
end
