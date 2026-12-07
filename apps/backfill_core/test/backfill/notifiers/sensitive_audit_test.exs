# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Notifiers.SensitiveAuditTest do
  use Backfill.DataCase, async: false

  alias Ash.Resource.Info
  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Domains.Ledger
  alias Backfill.Resources.AuditLog
  alias Backfill.Resources.Finance.Vendor
  alias Backfill.Workers.AuditLogWorker

  test "a legacy queued payload cannot reintroduce a tax number into history" do
    {_user, tenant, _membership} = AccountsFixtures.user_with_tenant_fixture()

    attrs = %{
      "tenant_id" => tenant.id,
      "actor_type" => "system",
      "action" => "vendor.update",
      "resource_type" => "vendor",
      "summary" => "Legacy vendor update",
      "metadata" => %{
        "changes" => %{"tax_id_number" => %{"from" => "000000001", "to" => "000000002"}}
      }
    }

    assert :ok = AuditLogWorker.perform(%Oban.Job{args: attrs})
    entry = Repo.with_tenant(tenant.id, fn -> Repo.get_by!(AuditLog, tenant_id: tenant.id) end)
    assert entry.metadata["changes"]["tax_id_number"] == %{"redacted" => true}
  end

  test "sensitive changes retain attribution without copying tax numbers into jobs or history" do
    {user, tenant, membership} = AccountsFixtures.user_with_tenant_fixture()
    actor = Actor.new(user, tenant, membership)
    old_tax = "000000001"
    new_tax = "000000002"
    assert Info.attribute(Vendor, :tax_id_number).sensitive?

    vendor =
      Ledger.create_canonical_vendor!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: Ecto.UUID.generate(),
          name: "Privacy synthetic vendor",
          tax_id_type: :ssn,
          tax_id_number: old_tax
        },
        tenant: tenant.id,
        actor: actor
      )

    changed =
      vendor
      |> Ash.Changeset.for_update(
        :update,
        %{tax_id_number: new_tax, name: "Updated synthetic vendor"},
        tenant: tenant.id,
        actor: actor
      )
      |> Ash.update!()

    job =
      Repo.one!(
        from(j in Oban.Job,
          where:
            j.worker == "Backfill.Workers.AuditLogWorker" and
              fragment("?->>'resource_id'", j.args) == ^vendor.id and
              fragment("?->>'action'", j.args) == "vendor.update"
        )
      )

    assert job.args["metadata"]["changes"]["tax_id_number"] == %{"redacted" => true}
    assert job.args["actor_id"] == user.id
    assert job.args["metadata"]["changes"]["name"]["to"] == "Updated synthetic vendor"

    assert :ok = AuditLogWorker.perform(job)

    changed
    |> Ash.Changeset.for_update(:update, %{tax_id_number: nil}, tenant: tenant.id, actor: actor)
    |> Ash.update!()

    entry =
      Repo.with_tenant(tenant.id, fn ->
        Repo.get_by!(AuditLog,
          tenant_id: tenant.id,
          resource_id: vendor.id,
          action: "vendor.update"
        )
      end)

    assert entry.metadata["changes"]["tax_id_number"] == %{"redacted" => true}
    assert entry.actor_type == "user"
    assert entry.actor_id == user.id

    assert Repo.get!(Oban.Job, job.id).args["metadata"]["changes"]["tax_id_number"] == %{
             "redacted" => true
           }
  end
end
