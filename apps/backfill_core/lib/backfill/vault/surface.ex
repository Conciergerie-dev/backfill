# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Vault.Surface do
  @moduledoc "A whitelisted Backfill.Vault ciphertext storage surface."

  @enforce_keys [:name, :table, :ciphertext_column, :primary_key_type, :scope]
  defstruct [:name, :table, :ciphertext_column, :primary_key_type, :scope, nullable?: false]

  @type scope :: :tenant_root | :tenant | :global
  @type t :: %__MODULE__{
          name: String.t(),
          table: String.t(),
          ciphertext_column: String.t(),
          primary_key_type: :uuid | :smallint,
          scope: scope(),
          nullable?: boolean()
        }
end
