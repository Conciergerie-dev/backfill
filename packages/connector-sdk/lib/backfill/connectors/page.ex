# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: Apache-2.0

defmodule Backfill.Connectors.Page do
  @moduledoc """
  A bounded source page and proposed checkpoint.

  `done?` explicitly ends this run. `next_checkpoint` is JSON-compatible opaque
  provider state, committed only by the host. On an empty page, return the previous
  checkpoint unless the provider has explicitly advanced it. `context` augments
  stream preparation data for normalization and must not contain secrets.
  """

  @enforce_keys [:records, :next_checkpoint, :done?]
  defstruct [:records, :next_checkpoint, :done?, context: %{}]

  @type t :: %__MODULE__{
          records: [map()],
          next_checkpoint: term(),
          done?: boolean(),
          context: map()
        }
end
