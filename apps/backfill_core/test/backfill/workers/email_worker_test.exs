# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.EmailWorkerTest do
  use Backfill.DataCase, async: false

  import Backfill.AccountsFixtures
  import Backfill.TenantsFixtures

  alias Backfill.Domains.Notifications, as: NotificationsDomain
  alias Backfill.NotificationPreferences
  alias Backfill.Repo
  alias Backfill.Workers.EmailWorker

  setup do
    tenant = tenant_fixture()
    {user, _tenant, _tu} = user_with_tenant_fixture(%{tenant: tenant})
    Repo.put_tenant(tenant.id)
    %{tenant: tenant, user: user}
  end

  describe "enqueue_type?/1" do
    test "distinguishes email-worthy bell notifications from bell-only notifications" do
      assert EmailWorker.enqueue_type?("import_failed")
      assert EmailWorker.enqueue_type?("connection_unhealthy")

      refute EmailWorker.enqueue_type?("quarantine_spike")
      refute EmailWorker.enqueue_type?("recurring_template_failed")
      refute EmailWorker.enqueue_type?("invite_accepted")
    end
  end

  describe "perform/1" do
    test "queued trial and subscription notifications cancel without sending", %{
      tenant: tenant,
      user: user
    } do
      for type <-
            ~w(trial_welcome trial_drip trial_ending trial_expired billing_payment_failed billing_checkout_completed billing_subscription_changed billing_subscription_canceled) do
        {:ok, notification} =
          NotificationsDomain.create_notification(
            %{
              tenant_id: tenant.id,
              user_id: user.id,
              type: type,
              title: "Legacy notice",
              body: "Old notice",
              severity: :info
            },
            tenant: tenant.id
          )

        refute EmailWorker.enqueue_type?(type)
        job = %Oban.Job{args: %{"notification_id" => notification.id, "tenant_id" => tenant.id}}
        assert {:cancel, {:unsupported_notification_type, ^type}} = EmailWorker.perform(job)
      end

      Swoosh.TestAssertions.assert_no_email_sent()
    end

    test "delivers email for import_failed notification", %{tenant: tenant, user: user} do
      {:ok, notification} =
        NotificationsDomain.create_notification(
          %{
            tenant_id: tenant.id,
            user_id: user.id,
            type: :import_failed,
            title: "Import failed: stripe",
            body: "payments import failed — connection timeout",
            severity: :critical,
            link: "/imports",
            metadata: %{connector: "stripe"}
          },
          tenant: tenant.id
        )

      job = %Oban.Job{
        args: %{
          "notification_id" => notification.id,
          "tenant_id" => tenant.id
        }
      }

      assert :ok = EmailWorker.perform(job)
    end

    test "delivers email for connection_degraded notification", %{tenant: tenant, user: user} do
      {:ok, notification} =
        NotificationsDomain.create_notification(
          %{
            tenant_id: tenant.id,
            user_id: user.id,
            type: :connection_degraded,
            title: "Connection degraded: Stripe",
            body: "Stripe connection is experiencing issues",
            severity: :warning,
            link: "/connections",
            metadata: %{connection_name: "Stripe"}
          },
          tenant: tenant.id
        )

      job = %Oban.Job{
        args: %{
          "notification_id" => notification.id,
          "tenant_id" => tenant.id
        }
      }

      assert :ok = EmailWorker.perform(job)
    end

    test "delivers email for connection_unhealthy notification", %{tenant: tenant, user: user} do
      {:ok, notification} =
        NotificationsDomain.create_notification(
          %{
            tenant_id: tenant.id,
            user_id: user.id,
            type: :connection_unhealthy,
            title: "Connection unhealthy: Stripe",
            body: "Stripe connection is unhealthy",
            severity: :critical,
            link: "/connections",
            metadata: %{connection_name: "Stripe"}
          },
          tenant: tenant.id
        )

      job = %Oban.Job{
        args: %{
          "notification_id" => notification.id,
          "tenant_id" => tenant.id
        }
      }

      assert :ok = EmailWorker.perform(job)
    end

    test "delivers email for invite_sent notification", %{tenant: tenant, user: user} do
      {:ok, notification} =
        NotificationsDomain.create_notification(
          %{
            tenant_id: tenant.id,
            user_id: user.id,
            type: :invite_sent,
            title: "Invite sent",
            body: "Invitation sent to new@example.com",
            severity: :info,
            metadata: %{invited_email: "new@example.com"}
          },
          tenant: tenant.id
        )

      job = %Oban.Job{
        args: %{
          "notification_id" => notification.id,
          "tenant_id" => tenant.id
        }
      }

      assert :ok = EmailWorker.perform(job)
    end

    test "cancels when notification not found", %{tenant: tenant} do
      job = %Oban.Job{
        args: %{
          "notification_id" => Ecto.UUID.generate(),
          "tenant_id" => tenant.id
        }
      }

      assert {:cancel, :notification_not_found} = EmailWorker.perform(job)
    end

    test "delivers email using notification user_id", %{tenant: tenant, user: user} do
      {:ok, notification} =
        NotificationsDomain.create_notification(
          %{
            tenant_id: tenant.id,
            user_id: user.id,
            type: :import_failed,
            title: "Import failed",
            body: "Something went wrong",
            severity: :critical
          },
          tenant: tenant.id
        )

      job = %Oban.Job{
        args: %{
          "notification_id" => notification.id,
          "tenant_id" => tenant.id
        }
      }

      assert :ok = EmailWorker.perform(job)
    end

    test "cancels unsupported notification types", %{tenant: tenant, user: user} do
      {:ok, notification} =
        NotificationsDomain.create_notification(
          %{
            tenant_id: tenant.id,
            user_id: user.id,
            type: :unsupported_type,
            title: "Unsupported",
            body: "Unsupported",
            severity: :info
          },
          tenant: tenant.id
        )

      job = %Oban.Job{
        args: %{
          "notification_id" => notification.id,
          "tenant_id" => tenant.id
        }
      }

      assert {:cancel, {:unsupported_notification_type, "unsupported_type"}} =
               EmailWorker.perform(job)
    end

    test "cancels when the recipient has disabled the category", %{tenant: tenant, user: user} do
      {:ok, _preference} =
        NotificationPreferences.set_email_enabled(
          tenant.id,
          user.id,
          :operational,
          false,
          authorize?: false
        )

      {:ok, notification} =
        NotificationsDomain.create_notification(
          %{
            tenant_id: tenant.id,
            user_id: user.id,
            type: :import_failed,
            title: "Import failed",
            body: "Something went wrong",
            severity: :critical
          },
          tenant: tenant.id
        )

      job = %Oban.Job{
        args: %{
          "notification_id" => notification.id,
          "tenant_id" => tenant.id
        }
      }

      assert {:cancel, {:email_disabled, :operational}} = EmailWorker.perform(job)
    end
  end
end
