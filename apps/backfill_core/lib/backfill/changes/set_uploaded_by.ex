# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Changes.SetUploadedBy do
  @moduledoc """
  Ash change that sets `uploaded_by` from the actor's tenant_user ID.

  Prevents callers from spoofing uploader attribution. Nullable for
  system/import operations where no tenant_user exists.
  """
  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, context) do
    uploaded_by = Backfill.Actor.tenant_user_id(context.actor)
    Ash.Changeset.force_change_attribute(changeset, :uploaded_by, uploaded_by)
  end
end
