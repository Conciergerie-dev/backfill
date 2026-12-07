# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Checks.OwnNotificationPreference do
  @moduledoc """
  Authorizes a user to read or mutate only their own notification preference rows.
  """
  use Ash.Policy.FilterCheck

  @impl true
  def describe(_opts) do
    "actor owns the notification preference"
  end

  @impl true
  def filter(
        %{user: %{id: user_id}, tenant: %{id: tenant_id}},
        %{changeset: %Ash.Changeset{} = changeset},
        _opts
      ) do
    preference_user_id = Ash.Changeset.get_attribute(changeset, :user_id)
    preference_tenant_id = Ash.Changeset.get_attribute(changeset, :tenant_id)

    preference_user_id == user_id and preference_tenant_id == tenant_id
  end

  def filter(%{user: %{id: user_id}}, _context, _opts) do
    expr(user_id == ^user_id)
  end

  def filter(_actor, _context, _opts), do: false
end
