# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.EmailWorkerAuthorizationTest do
  use Backfill.DataCase, async: false

  alias Backfill.{AccountsFixtures, Actor, Notifications, UserManagement}
  alias Backfill.Domains.Platform
  alias Backfill.Workers.EmailWorker

  setup do
    {admin, tenant, admin_membership} = AccountsFixtures.user_with_tenant_fixture()
    {recipient, membership} = AccountsFixtures.add_user_to_tenant(tenant, role: :member)

    {:ok, notification} =
      Notifications.notify!(tenant.id, %{
        type: :import_failed,
        title: "Private import failure",
        body: "SYNTHETIC_TENANT_DETAIL",
        severity: :critical,
        user_id: recipient.id,
        metadata: %{connector: "mercury"}
      })

    job =
      Repo.one!(
        from(j in Oban.Job,
          where:
            j.worker == "Backfill.Workers.EmailWorker" and
              fragment("?->>'notification_id'", j.args) == ^notification.id
        )
      )

    %{
      actor: Actor.new(admin, tenant, admin_membership),
      tenant: tenant,
      recipient: recipient,
      membership: membership,
      job: job
    }
  end

  test "a queued retry is cancelled after its recipient is removed", ctx do
    assert :ok = UserManagement.remove_user(ctx.tenant, ctx.membership, actor: ctx.actor)
    assert {:cancel, :membership_inactive} = EmailWorker.perform(%{ctx.job | attempt: 2})
    Swoosh.TestAssertions.assert_no_email_sent()
  end

  test "deactivated accounts cannot receive an already queued notification", ctx do
    ctx.recipient
    |> Ecto.Changeset.change(deactivated_at: DateTime.utc_now())
    |> Repo.update!()

    assert {:cancel, :user_inactive} = EmailWorker.perform(ctx.job)
    Swoosh.TestAssertions.assert_no_email_sent()
  end

  test "a pending membership cannot receive company notification content", ctx do
    Platform.destroy_tenant_user!(ctx.membership, tenant: ctx.tenant.id, authorize?: false)

    Platform.create_tenant_user!(
      %{
        tenant_id: ctx.tenant.id,
        user_id: ctx.recipient.id,
        role: :member,
        invite_status: :pending
      },
      tenant: ctx.tenant.id,
      authorize?: false
    )

    assert {:cancel, :membership_inactive} = EmailWorker.perform(ctx.job)
    Swoosh.TestAssertions.assert_no_email_sent()
  end

  test "an override recipient must belong to this notification's tenant", ctx do
    {other, _tenant, _membership} = AccountsFixtures.user_with_tenant_fixture()
    job = %{ctx.job | args: Map.put(ctx.job.args, "user_id", other.id)}

    assert {:cancel, :membership_inactive} = EmailWorker.perform(job)
    Swoosh.TestAssertions.assert_no_email_sent()
  end

  test "a current accepted member still receives the queued content", ctx do
    assert :ok = EmailWorker.perform(ctx.job)
    assert_receive {:email, email}
    assert {"", ctx.recipient.email} in email.to
    assert email.text_body =~ "SYNTHETIC_TENANT_DETAIL"
  end
end
