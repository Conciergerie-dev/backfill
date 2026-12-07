# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Shared.DescriptionOnlyLineDetail do
  @moduledoc """
  Typed detail for non-posting description rows.
  """

  defstruct type: "description_only",
            metadata: %{}

  @type t :: %__MODULE__{
          type: String.t(),
          metadata: map()
        }
end
