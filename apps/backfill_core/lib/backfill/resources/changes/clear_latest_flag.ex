# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Changes.ClearLatestFlag do
  @moduledoc """
  Ensures only one canonical document version holds the `latest` flag per document.
  """

  use Ash.Resource.Change
  import Ecto.Query

  alias Ash.Changeset
  alias Backfill.Repo
  alias Backfill.Resources.CanonicalVersion

  @impl true
  def change(changeset, _opts, _context) do
    Changeset.before_action(changeset, fn changeset ->
      document_id = Changeset.get_attribute(changeset, :document_id)
      tenant_id = Changeset.get_attribute(changeset, :tenant_id)

      if document_id do
        from(v in CanonicalVersion,
          where:
            v.document_id == ^document_id and v.latest == true and
              v.tenant_id == ^tenant_id
        )
        |> Repo.update_all(set: [latest: false])
      end

      changeset
    end)
  end
end
