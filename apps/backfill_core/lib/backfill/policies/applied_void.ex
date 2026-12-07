# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.AppliedVoid do
  @moduledoc "Durable policy output for a void, including one that produced no journal entry."
  use Ecto.Schema
  import Ecto.Query
  alias Backfill.Repo
  alias Backfill.Resources.CanonicalVersion

  @primary_key {:version_id, Ecto.UUID, autogenerate: false}
  schema "applied_policy_voids" do
    field(:tenant_id, Ecto.UUID)
    field(:document_id, Ecto.UUID)
    field(:confirmed, :boolean, default: false)
  end

  def record(version) do
    source =
      from(v in CanonicalVersion,
        where:
          v.id == ^version.id and v.tenant_id == ^version.tenant_id and
            v.document_id == ^version.document_id and
            v.version_type == :tombstone,
        select: %{
          tenant_id: v.tenant_id,
          document_id: v.document_id,
          version_id: v.id,
          confirmed: true
        }
      )

    Repo.with_tenant(version.tenant_id, fn ->
      Repo.insert_all(__MODULE__, source,
        on_conflict: [set: [confirmed: true]],
        conflict_target: :version_id
      )
    end)
    |> case do
      {1, _} -> :ok
      {0, _} -> {:error, :void_version_missing}
    end
  end
end
