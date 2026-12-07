# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Checks.OwnNotification do
  @moduledoc """
  Authorizes a user to mutate only their own notification rows.
  """
  use Ash.Policy.FilterCheck

  @impl true
  def describe(_opts) do
    "actor owns the notification"
  end

  @impl true
  def filter(
        %{user: %{id: user_id}, tenant: %{id: tenant_id}},
        %{changeset: %Ash.Changeset{data: notification}},
        _opts
      ) do
    notification.user_id == user_id and notification.tenant_id == tenant_id
  end

  def filter(%{user: %{id: user_id}}, _context, _opts) do
    expr(user_id == ^user_id)
  end

  def filter(_actor, _context, _opts), do: false
end
