# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Shared.Contact do
  @moduledoc """
  Standardized contact information structure.

  Used across entity-type canonicals (Customer, Vendor) to represent
  contact persons associated with the entity.

  ## Fields

  - `name` - Contact's full name
  - `email` - Contact's email address
  - `phone` - Contact's phone number
  - `title` - Contact's job title
  - `role` - Contact's role (e.g., "billing", "technical", "primary")
  - `is_primary` - Whether this is the primary contact (default: false)
  - `metadata` - Additional connector-specific data

  ## Examples

      %Contact{
        name: "John Doe",
        email: "john.doe@example.com",
        phone: "+1-555-0123",
        title: "CFO",
        role: "billing",
        is_primary: true
      }
  """

  defstruct [
    :name,
    :email,
    :phone,
    :title,
    :role,
    is_primary: false,
    metadata: %{}
  ]

  @type t :: %__MODULE__{
          name: String.t() | nil,
          email: String.t() | nil,
          phone: String.t() | nil,
          title: String.t() | nil,
          role: String.t() | nil,
          is_primary: boolean(),
          metadata: map()
        }
end
