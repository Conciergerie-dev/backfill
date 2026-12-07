# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Types.Address do
  @moduledoc """
  Embedded address type for business and legal addresses.
  Stored as JSONB in the database.
  """
  use Ash.Type.NewType,
    subtype_of: :map,
    constraints: [
      fields: [
        street: [type: :string],
        street2: [type: :string],
        city: [type: :string],
        state: [type: :string],
        postal_code: [type: :string],
        country: [type: :string]
      ]
    ]
end
