# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Tenants.Changes.HashClosingPassword do
  @moduledoc """
  Hashes the plaintext closing-date password before storing it on the tenant.
  """
  use Ash.Resource.Change

  alias Ash.Changeset
  alias Ash.Error.Changes.InvalidArgument

  @impl true
  def change(changeset, _opts, _context) do
    password = Changeset.get_argument(changeset, :password)

    if is_binary(password) and String.trim(password) != "" do
      Changeset.force_change_attribute(
        changeset,
        :closing_date_password_hash,
        Bcrypt.hash_pwd_salt(password)
      )
    else
      Changeset.add_error(
        changeset,
        InvalidArgument.exception(field: :password, message: "must not be blank")
      )
    end
  end
end
