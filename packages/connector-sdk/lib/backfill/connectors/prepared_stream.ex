# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: Apache-2.0

defmodule Backfill.Connectors.PreparedStream do
  @moduledoc """
  Resolved provider partition and transient mapping data.

  Discovery happens before checkpoint lookup. The partition must remain stable
  across package upgrades; mapping context may contain discovered source aliases,
  but never credentials or host persistence structs.
  """

  @enforce_keys [:partition]
  defstruct [:partition, context: %{}]

  @type t :: %__MODULE__{partition: map() | nil, context: map()}
end
