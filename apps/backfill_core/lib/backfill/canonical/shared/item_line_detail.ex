# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Shared.ItemLineDetail do
  @moduledoc """
  Typed detail for product/service-style transaction lines.
  """

  defstruct type: "item",
            item_id: nil,
            sku: nil,
            quantity: nil,
            unit_amount: nil,
            account_id: nil,
            class_id: nil,
            location_id: nil,
            product: %{},
            metadata: %{}

  @type t :: %__MODULE__{
          type: String.t(),
          item_id: String.t() | nil,
          sku: String.t() | nil,
          quantity: Decimal.t() | nil,
          unit_amount: Decimal.t() | nil,
          account_id: String.t() | nil,
          class_id: String.t() | nil,
          location_id: String.t() | nil,
          product: map(),
          metadata: map()
        }
end
