# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Privacy.DeletionManifest do
  @moduledoc "Durable storage cleanup instructions that outlive a deleted company."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: false}
  schema "tenant_deletion_manifests" do
    field(:tenant_id, :binary_id)
    field(:kind, :string, default: "company")
    field(:storage, :map)
    field(:export_roots, {:array, :string}, default: [])
    field(:storage_keys, {:array, :string}, default: [])
    timestamps(type: :utc_datetime_usec)
  end
end
