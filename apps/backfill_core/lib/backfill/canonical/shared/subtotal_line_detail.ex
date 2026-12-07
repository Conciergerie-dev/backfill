# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Shared.SubTotalLineDetail do
  @moduledoc """
  Typed detail for subtotal display rows.
  """

  defstruct type: "subtotal",
            subtotal_amount: nil,
            metadata: %{}

  @type t :: %__MODULE__{
          type: String.t(),
          subtotal_amount: Decimal.t() | nil,
          metadata: map()
        }
end
