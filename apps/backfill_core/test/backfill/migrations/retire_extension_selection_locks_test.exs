# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Migrations.RetireExtensionSelectionLocksTest do
  use Backfill.DataCase, async: true

  import Backfill.TenantsFixtures

  setup do
    tenant = tenant_fixture()

    %{rows: [[extension_id]]} =
      Repo.with_tenant(tenant.id, fn ->
        Repo.query!(
          """
          INSERT INTO extensions (tenant_id, extension_key, inserted_at, updated_at)
          VALUES ($1::text::uuid, 'historical', now(), now()) RETURNING id
          """,
          [tenant.id]
        )
      end)

    %{tenant: tenant, extension_id: extension_id}
  end

  test "retained extension identities can be updated and deleted", %{
    tenant: tenant,
    extension_id: id
  } do
    Repo.with_tenant(tenant.id, fn ->
      assert %{rows: [[true]]} =
               Repo.query!(
                 "UPDATE extensions SET enabled = true WHERE id = $1 RETURNING enabled",
                 [id]
               )

      assert %{num_rows: 1} = Repo.query!("DELETE FROM extensions WHERE id = $1", [id])
    end)
  end

  test "retained versions can be written and an active version still has a protected reference",
       context do
    Repo.with_tenant(context.tenant.id, fn ->
      %{rows: [[version_id]]} =
        Repo.query!(
          """
          INSERT INTO extension_versions
            (tenant_id, extension_id, version, content_digest, inserted_at, updated_at)
          VALUES ($1::text::uuid, $2, 1, $3, now(), now()) RETURNING id
          """,
          [context.tenant.id, context.extension_id, String.duplicate("a", 64)]
        )

      assert Repo.query!(
               "UPDATE extension_versions SET semver = '1.0.0' WHERE id = $1 RETURNING semver",
               [version_id]
             ).rows == [["1.0.0"]]

      Repo.query!("UPDATE extensions SET active_version_id = $1 WHERE id = $2", [
        version_id,
        context.extension_id
      ])

      delete_version = "DELETE FROM extension_versions WHERE id = $1"

      # PostgreSQL 18 reports an ON DELETE RESTRICT key as restrict_violation.
      assert {:error, %Postgrex.Error{postgres: %{code: code}}} =
               Repo.query(delete_version, [version_id], mode: :savepoint)

      assert code in [:foreign_key_violation, :restrict_violation]

      Repo.query!("UPDATE extensions SET active_version_id = NULL WHERE id = $1", [
        context.extension_id
      ])

      assert Repo.query!(delete_version, [version_id]).num_rows == 1
    end)
  end
end
