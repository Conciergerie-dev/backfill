# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Changes.AssignVersionSequence do
  @moduledoc """
  Assigns a monotonic per-document sequence to canonical versions.
  """
  use Ash.Resource.Change

  alias Ash.Changeset
  alias Backfill.Repo

  @impl true
  def change(changeset, _opts, _context) do
    Changeset.before_action(changeset, fn changeset ->
      case Changeset.get_attribute(changeset, :version_sequence) do
        value when is_integer(value) ->
          changeset

        _ ->
          tenant_id = Changeset.get_attribute(changeset, :tenant_id)
          document_id = Changeset.get_attribute(changeset, :document_id)

          if tenant_id && document_id do
            Repo.put_tenant(to_string(tenant_id))

            Repo.document_version_xact_lock(tenant_id, document_id)

            next_sequence =
              Repo.query!(
                """
                SELECT COALESCE(MAX(version_sequence), 0) + 1
                FROM canonical_versions
                WHERE tenant_id = $1::uuid
                  AND document_id = $2::uuid
                """,
                [uuid_param(tenant_id), uuid_param(document_id)]
              ).rows
              |> List.first()
              |> List.first()

            Changeset.force_change_attribute(changeset, :version_sequence, next_sequence)
          else
            changeset
          end
      end
    end)
  end

  defp uuid_param(value) when is_binary(value) and byte_size(value) == 16, do: value
  defp uuid_param(value), do: Ecto.UUID.dump!(to_string(value))
end
