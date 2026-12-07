# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: Apache-2.0

defmodule Backfill.Connectors.Stream do
  @moduledoc """
  A declared import stream. Cursor format changes require an explicit migration.
  """

  @enforce_keys [:key, :label]
  defstruct [:key, :label, :schedule, mode: :poll, default_enabled?: false, cursor_version: 1]

  @type t :: %__MODULE__{
          key: String.t(),
          label: String.t(),
          schedule: String.t() | nil,
          mode: :poll | :backfill,
          default_enabled?: boolean(),
          cursor_version: pos_integer()
        }
end
