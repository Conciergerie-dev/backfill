# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Registration do
  @moduledoc """
  Validated module and immutable implementation identity.

  The identity binds the actual compiled module, declarative contract, selected
  package artifact and host version. Store it with durable jobs; an incompatible
  or changed implementation must not silently execute a previously pinned job.
  """

  alias Backfill.Connectors.Descriptor

  @enforce_keys [:module, :descriptor, :identity]
  defstruct [:module, :descriptor, :identity]

  @type t :: %__MODULE__{module: module(), descriptor: Descriptor.t(), identity: map()}
end
