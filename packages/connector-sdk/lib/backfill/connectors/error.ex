# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: Apache-2.0

defmodule Backfill.Connectors.Error do
  @moduledoc """
  Classified provider or configuration failure. Messages and details must be
  sanitized: never include credentials, request headers or raw provider bodies.
  The host owns retry decisions and bounds any provider retry-after suggestion.
  """

  @enforce_keys [:kind, :message]
  defstruct [:kind, :message, :retry_after_ms, details: %{}]

  @type kind ::
          :auth
          | :throttled
          | :transient
          | :invalid_payload
          | :invalid_config
          | :unsupported
          | :timeout
  @type t :: %__MODULE__{
          kind: kind(),
          message: String.t(),
          retry_after_ms: non_neg_integer() | nil,
          details: map()
        }
end
