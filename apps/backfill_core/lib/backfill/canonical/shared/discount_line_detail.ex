# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Shared.DiscountLineDetail do
  @moduledoc """
  Typed detail for document-level or line-level discount rows.
  """

  defstruct type: "discount",
            discount_amount: nil,
            discount_percent: nil,
            basis_amount: nil,
            metadata: %{}

  @type t :: %__MODULE__{
          type: String.t(),
          discount_amount: Decimal.t() | nil,
          discount_percent: Decimal.t() | nil,
          basis_amount: Decimal.t() | nil,
          metadata: map()
        }
end
