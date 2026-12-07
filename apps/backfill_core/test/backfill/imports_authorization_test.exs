# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.ImportsAuthorizationTest do
  use Backfill.DataCase, async: false

  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Domains.Import
  alias Backfill.Imports

  for {action, status} <- [
        {:pause_import, :running},
        {:resume_import, :paused},
        {:cancel_import, :running}
      ] do
    test "#{action} denies missing actors and actors from another tenant" do
      {user, tenant, membership} = AccountsFixtures.user_with_tenant_fixture(%{role: :member})
      {_other_user, other_tenant, _membership} = AccountsFixtures.user_with_tenant_fixture()

      job =
        Import.create_import_job!(
          %{
            connector: "mercury",
            connection_id: "authorization-test",
            stream: "bank_transactions",
            status: unquote(status)
          },
          tenant: other_tenant.id,
          authorize?: false
        )

      assert {:error, _} = apply(Imports, unquote(action), [job.id, other_tenant.id])

      assert {:error, _} =
               apply(Imports, unquote(action), [
                 job.id,
                 other_tenant.id,
                 [actor: Actor.new(user, tenant, membership)]
               ])

      persisted = Import.get_import_job!(job.id, tenant: other_tenant.id, authorize?: false)
      assert persisted.status == unquote(status)
      assert persisted.paused_at == job.paused_at
      assert persisted.completed_at == job.completed_at

      refute Repo.exists?(
               from(j in Oban.Job,
                 where: fragment("?->>'import_job_id'", j.args) == ^job.id
               )
             )
    end
  end
end
