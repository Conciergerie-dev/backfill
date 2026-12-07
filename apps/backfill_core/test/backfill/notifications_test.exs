# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.NotificationsTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Backfill.AccountsFixtures
  import Backfill.TenantsFixtures
  import Swoosh.TestAssertions

  alias Backfill.NotificationPreferences
  alias Backfill.Notifications
  alias Backfill.Repo

  setup do
    tenant = tenant_fixture()
    {user, _tenant, _tu} = user_with_tenant_fixture(%{tenant: tenant})
    Repo.put_tenant(tenant.id)
    %{tenant: tenant, user: user}
  end

  describe "notify!/2" do
    test "creates a notification record for a specific user", %{tenant: tenant, user: user} do
      {:ok, notification} =
        Notifications.notify!(tenant.id, %{
          type: :import_failed,
          title: "Import failed: stripe",
          body: "payments import failed",
          severity: :critical,
          link: "/imports",
          user_id: user.id,
          metadata: %{import_job_id: "test-123"}
        })

      assert notification.type == "import_failed"
      assert notification.title == "Import failed: stripe"
      assert notification.body == "payments import failed"
      assert notification.severity == :critical
      assert notification.link == "/imports"
      assert notification.user_id == user.id
      assert notification.metadata["import_job_id"] == "test-123"
      assert is_nil(notification.read_at)
    end

    test "materializes tenant-wide notifications per accepted user", %{
      tenant: tenant,
      user: user
    } do
      {second_user, _tenant_user} = add_user_to_tenant(tenant)

      {:ok, notification} =
        Notifications.notify!(tenant.id, %{
          type: :connection_degraded,
          title: "Connection degraded",
          body: "Stripe connection is degraded",
          severity: :warning,
          link: "/connections"
        })

      assert notification.type == "connection_degraded"
      assert notification.user_id in [user.id, second_user.id]

      {:ok, first_user_notifications} = Notifications.list_recent(tenant.id, user.id)
      {:ok, second_user_notifications} = Notifications.list_recent(tenant.id, second_user.id)

      assert [first_user_notification] = first_user_notifications
      assert [second_user_notification] = second_user_notifications
      assert first_user_notification.type == "connection_degraded"
      assert second_user_notification.type == "connection_degraded"
      assert first_user_notification.id != second_user_notification.id
    end

    test "broadcasts notification via PubSub", %{tenant: tenant, user: user} do
      Notifications.subscribe(user.id)

      {:ok, _notification} =
        Notifications.notify!(tenant.id, %{
          type: :invite_sent,
          title: "Invite sent",
          body: "Invitation sent to test@example.com",
          severity: :info,
          user_id: user.id
        })

      assert_receive {:new_notification, notification}
      assert notification.type == "invite_sent"
      assert notification.title == "Invite sent"
    end

    test "enqueues email worker for email-worthy types", %{tenant: tenant, user: user} do
      {:ok, _notification} =
        Notifications.notify!(tenant.id, %{
          type: :import_failed,
          title: "Import failed",
          body: "Something went wrong",
          severity: :critical,
          user_id: user.id
        })

      assert_enqueued(worker: Backfill.Workers.EmailWorker, queue: :email)
    end

    test "enqueues one email worker per tenant user for tenant-wide email types", %{
      tenant: tenant,
      user: user
    } do
      {second_user, _tenant_user} = add_user_to_tenant(tenant)

      {:ok, _notification} =
        Notifications.notify!(tenant.id, %{
          type: :import_failed,
          title: "Import failed",
          body: "Something went wrong",
          severity: :critical
        })

      jobs = all_enqueued(worker: Backfill.Workers.EmailWorker)

      assert length(jobs) == 2

      notification_ids =
        jobs
        |> Enum.map(& &1.args["notification_id"])
        |> MapSet.new()

      {:ok, notifications} = Notifications.list_recent(tenant.id, second_user.id)
      [second_user_notification] = notifications

      assert MapSet.member?(notification_ids, second_user_notification.id)

      user_ids =
        jobs
        |> Enum.map(& &1.args["user_id"])
        |> MapSet.new()

      assert user_ids == MapSet.new([user.id, second_user.id])
    end

    test "does not enqueue email for invite_sent type", %{tenant: tenant, user: user} do
      {:ok, _notification} =
        Notifications.notify!(tenant.id, %{
          type: :invite_sent,
          title: "Invite sent",
          body: "test@example.com",
          severity: :info,
          user_id: user.id
        })

      refute_enqueued(worker: Backfill.Workers.EmailWorker)
    end
  end

  describe "email_users!/4" do
    test "sends weekly digests with unsubscribe metadata", %{tenant: tenant, user: user} do
      assert {:ok, _preference} =
               NotificationPreferences.set_email_enabled(
                 tenant.id,
                 user.id,
                 :digest_weekly,
                 true,
                 authorize?: false
               )

      assert :ok =
               Notifications.email_users!(
                 tenant.id,
                 [user.id],
                 %{
                   type: :digest_weekly,
                   title: "Weekly digest",
                   body: "Review this week’s bookkeeping.",
                   link: "/"
                 },
                 :digest_weekly
               )

      assert_email_sent(fn email ->
        email.headers["X-PM-Message-Stream"] == "broadcast" and
          email.headers["List-Unsubscribe-Post"] == "List-Unsubscribe=One-Click"
      end)
    end
  end

  describe "unread_count/2" do
    test "returns count of unread notifications", %{tenant: tenant, user: user} do
      for i <- 1..3 do
        Notifications.notify!(tenant.id, %{
          type: :invite_sent,
          title: "Notification #{i}",
          body: "Body #{i}",
          severity: :info,
          user_id: user.id
        })
      end

      assert Notifications.unread_count(tenant.id, user.id) == 3
    end

    test "does not count read notifications", %{tenant: tenant, user: user} do
      {:ok, notification} =
        Notifications.notify!(tenant.id, %{
          type: :invite_sent,
          title: "Test",
          body: "Body",
          severity: :info,
          user_id: user.id
        })

      Notifications.mark_read!(notification, tenant.id)

      assert Notifications.unread_count(tenant.id, user.id) == 0
    end

    test "keeps tenant-wide read state isolated per user", %{tenant: tenant, user: user} do
      {second_user, _tenant_user} = add_user_to_tenant(tenant)

      {:ok, _notification} =
        Notifications.notify!(tenant.id, %{
          type: :invite_sent,
          title: "Tenant notice",
          body: "A tenant-wide notice",
          severity: :info
        })

      {:ok, first_user_notifications} = Notifications.list_recent(tenant.id, user.id)
      [first_user_notification] = first_user_notifications

      Notifications.mark_read!(first_user_notification, tenant.id)

      assert Notifications.unread_count(tenant.id, user.id) == 0
      assert Notifications.unread_count(tenant.id, second_user.id) == 1
    end
  end

  describe "mark_all_read!/2" do
    test "marks all notifications as read for a user", %{tenant: tenant, user: user} do
      for i <- 1..3 do
        Notifications.notify!(tenant.id, %{
          type: :invite_sent,
          title: "Notification #{i}",
          body: "Body #{i}",
          severity: :info,
          user_id: user.id
        })
      end

      assert Notifications.unread_count(tenant.id, user.id) == 3

      Notifications.mark_all_read!(tenant.id, user.id)

      assert Notifications.unread_count(tenant.id, user.id) == 0
    end
  end

  describe "list_recent/3" do
    test "returns recent notifications ordered by newest first", %{tenant: tenant, user: user} do
      for i <- 1..5 do
        Notifications.notify!(tenant.id, %{
          type: :invite_sent,
          title: "Notification #{i}",
          body: "Body #{i}",
          severity: :info,
          user_id: user.id
        })
      end

      {:ok, notifications} = Notifications.list_recent(tenant.id, user.id, limit: 3)

      assert length(notifications) == 3
      assert hd(notifications).title == "Notification 5"
    end
  end
end
