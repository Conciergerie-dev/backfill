# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Accounts.UserToken do
  @moduledoc "Hashed, expiring credentials for native sessions and password recovery."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "user_auth_tokens" do
    field(:token, :binary, redact: true)
    field(:context, :string)
    field(:sent_to, :string)
    belongs_to(:user, Backfill.Accounts.User)
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
