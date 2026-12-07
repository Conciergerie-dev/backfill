# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Encrypted.Binary do
  @moduledoc """
  Custom Cloak Ecto type for encrypted binary fields.

  Uses Backfill.Vault for envelope encryption of sensitive binary data.
  """
  use Cloak.Ecto.Binary, vault: Backfill.Vault
end
