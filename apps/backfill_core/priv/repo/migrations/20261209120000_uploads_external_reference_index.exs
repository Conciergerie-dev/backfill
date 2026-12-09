# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Repo.Migrations.UploadsExternalReferenceIndex do
  use Ecto.Migration

  @moduledoc "Makes a document deposited through the API idempotent on its external reference."

  def change do
    create unique_index(:uploads, ["tenant_id", "(meta->>'external_reference')"],
             name: "uploads_tenant_external_reference_index",
             where: "meta ? 'external_reference'"
           )
  end
end
