# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.DigestWorkerTest.PartialAdapter do
  use Swoosh.Adapter

  def deliver(email, _config) do
    recipient = email.to |> hd() |> elem(1)
    send(self(), {:digest_delivery, recipient})

    if recipient == Process.get(:digest_failing_recipient),
      do: {:error, :synthetic_provider_failure},
      else: {:ok, %{id: "synthetic-delivery"}}
  end
end

defmodule Backfill.Workers.DigestWorkerTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Backfill.AccountsFixtures
  import Backfill.TenantsFixtures
  import Swoosh.TestAssertions

  alias Backfill.Domains.{Inbox, Notifications}
  alias Backfill.Notifications, as: NotificationFacade
  alias Backfill.Repo
  alias Backfill.Resources.DigestRecipientSend
  alias Backfill.Tenants
  alias Backfill.Workers.{DigestScheduler, DigestWorker}

  describe "perform/1" do
    test "empty daily digest sends nothing" do
      tenant = tenant_fixture()
      {_admin, _admin_tu} = add_user_to_tenant(tenant, role: :admin)
      Repo.put_tenant(tenant.id)

      job = %Oban.Job{
        args: %{
          "tenant_id" => tenant.id,
          "digest_kind" => "daily",
          "period_start" => "2026-07-04"
        }
      }

      assert {:cancel, :empty_digest} = DigestWorker.perform(job)
      assert_no_email_sent()
    end

    test "daily digest sends email without creating a bell notification" do
      tenant = tenant_fixture()
      {admin, _admin_tu} = add_user_to_tenant(tenant, role: :admin)
      Repo.put_tenant(tenant.id)

      Inbox.create_task!(
        %{
          tenant_id: tenant.id,
          task_type: :import_error,
          priority: :high,
          title: "Review failed import",
          description: "Stripe invoices need review"
        },
        tenant: tenant.id,
        authorize?: false
      )

      job = %Oban.Job{
        args: %{
          "tenant_id" => tenant.id,
          "digest_kind" => "daily",
          "period_start" => "2026-07-04"
        }
      }

      assert :ok = DigestWorker.perform(job)

      assert_email_sent(fn email ->
        email.subject == "1 item need your attention - #{tenant.name}" and
          email.headers["X-PM-Message-Stream"] == "broadcast" and
          email.headers["List-Unsubscribe-Post"] == "List-Unsubscribe=One-Click" and
          email.text_body =~ "import error"
      end)

      assert {:ok, []} = NotificationFacade.list_recent(tenant.id, admin.id)
    end

    test "weekly digest records send ledger and is idempotent" do
      tenant = tenant_fixture()
      {admin, _admin_tu} = add_user_to_tenant(tenant, role: :admin)
      Repo.put_tenant(tenant.id)

      job = %Oban.Job{
        args: %{
          "tenant_id" => tenant.id,
          "digest_kind" => "weekly",
          "period_start" => "2026-06-29"
        }
      }

      assert :ok = DigestWorker.perform(job)
      assert {:cancel, :digest_already_sent} = DigestWorker.perform(job)

      assert_email_sent(fn email ->
        email.subject == "Your week in review - #{tenant.name}" and
          email.headers["X-PM-Message-Stream"] == "broadcast" and
          email.headers["List-Unsubscribe-Post"] == "List-Unsubscribe=One-Click"
      end)

      assert {:ok, []} = NotificationFacade.list_recent(tenant.id, admin.id)

      {:ok, send_record} =
        Notifications.get_digest_send(tenant.id, :weekly, ~D[2026-06-29],
          tenant: tenant.id,
          authorize?: false
        )

      assert send_record.digest_kind == :weekly
    end

    test "retry sends only failed recipients after a partially successful delivery" do
      original = Application.get_env(:backfill_core, Backfill.Mailer, [])
      Application.put_env(:backfill_core, Backfill.Mailer, adapter: __MODULE__.PartialAdapter)
      on_exit(fn -> Application.put_env(:backfill_core, Backfill.Mailer, original) end)

      tenant = tenant_fixture()
      {successful, _} = add_user_to_tenant(tenant, role: :admin)
      {failed, _} = add_user_to_tenant(tenant, role: :admin)
      Process.put(:digest_failing_recipient, failed.email)

      job = %Oban.Job{
        args: %{
          "tenant_id" => tenant.id,
          "digest_kind" => "weekly",
          "period_start" => "2026-06-29"
        }
      }

      assert {:error, {:digest_delivery_failed, [_]}} = DigestWorker.perform(job)
      assert_received {:digest_delivery, first}
      assert_received {:digest_delivery, second}
      assert Enum.sort([first, second]) == Enum.sort([successful.email, failed.email])

      assert [%{user_id: delivered_id}] =
               Notifications.list_digest_recipient_sends!(
                 tenant: tenant.id,
                 authorize?: false
               )

      assert delivered_id == successful.id

      Process.delete(:digest_failing_recipient)
      assert :ok = DigestWorker.perform(job)
      assert_received {:digest_delivery, retried}
      assert retried == failed.email
      refute_received {:digest_delivery, _}

      assert length(
               Notifications.list_digest_recipient_sends!(tenant: tenant.id, authorize?: false)
             ) == 2

      assert {:cancel, :digest_already_sent} = DigestWorker.perform(job)
    end

    test "legacy whole-period receipts prevent delivery without recipient receipts" do
      tenant = tenant_fixture()
      add_user_to_tenant(tenant, role: :admin)

      Notifications.create_digest_send!(
        %{
          tenant_id: tenant.id,
          digest_kind: :weekly,
          period_start: ~D[2026-06-29]
        },
        tenant: tenant.id,
        authorize?: false
      )

      assert {:cancel, :digest_already_sent} =
               DigestWorker.perform(%Oban.Job{
                 args: %{
                   "tenant_id" => tenant.id,
                   "digest_kind" => "weekly",
                   "period_start" => "2026-06-29"
                 }
               })

      assert [] = Notifications.list_digest_recipient_sends!(tenant: tenant.id, authorize?: false)
      assert_no_email_sent()
    end

    test "recipient receipts stay tenant scoped and are removed with their account or company" do
      tenant = tenant_fixture()
      other = tenant_fixture()
      user = user_fixture()
      other_user = user_fixture()

      receipt =
        Notifications.create_digest_recipient_send!(
          %{
            tenant_id: tenant.id,
            user_id: user.id,
            digest_kind: :weekly,
            period_start: ~D[2026-06-29]
          },
          tenant: tenant.id,
          authorize?: false
        )

      other_receipt =
        Notifications.create_digest_recipient_send!(
          %{
            tenant_id: other.id,
            user_id: other_user.id,
            digest_kind: :weekly,
            period_start: ~D[2026-06-29]
          },
          tenant: other.id,
          authorize?: false
        )

      assert [own] =
               Notifications.list_digest_recipient_sends!(tenant: tenant.id, authorize?: false)

      assert own.id == receipt.id
      Repo.delete!(user)
      assert [] = Notifications.list_digest_recipient_sends!(tenant: tenant.id, authorize?: false)

      assert [remaining] =
               Notifications.list_digest_recipient_sends!(tenant: other.id, authorize?: false)

      assert remaining.id == other_receipt.id

      assert {:ok, _} = Tenants.delete_tenant(other)

      Repo.with_tenant(other.id, fn ->
        refute Repo.get(DigestRecipientSend, other_receipt.id)
      end)
    end

    test "tenant-level digest setting disables a digest kind" do
      tenant = tenant_fixture()
      Repo.put_tenant(tenant.id)

      {:ok, tenant} =
        Tenants.update_tenant(tenant, %{
          digest_settings: %{"daily_enabled" => false, "weekly_enabled" => true}
        })

      job = %Oban.Job{
        args: %{
          "tenant_id" => tenant.id,
          "digest_kind" => "daily",
          "period_start" => "2026-07-04"
        }
      }

      assert {:cancel, {:digest_disabled, :daily}} = DigestWorker.perform(job)
    end
  end

  describe "due_digest_jobs/2" do
    test "returns daily and weekly jobs at tenant-local Monday send hour" do
      tenant =
        tenant_fixture(%{
          timezone: "America/Los_Angeles",
          digest_settings: %{"daily_enabled" => true, "weekly_enabled" => true}
        })

      jobs = DigestScheduler.due_digest_jobs(tenant, ~U[2026-07-06 14:30:00Z])

      assert %{kind: :daily, period_start: ~D[2026-07-05]} in jobs
      assert %{kind: :weekly, period_start: ~D[2026-06-29]} in jobs
    end

    test "re-enqueuing due digest jobs for the same period does not duplicate jobs" do
      tenant =
        tenant_fixture(%{
          timezone: "America/Los_Angeles",
          digest_settings: %{"daily_enabled" => true, "weekly_enabled" => true}
        })

      jobs = DigestScheduler.due_digest_jobs(tenant, ~U[2026-07-06 14:30:00Z])

      Enum.each(jobs, &DigestWorker.enqueue(tenant.id, &1.kind, &1.period_start))
      Enum.each(jobs, &DigestWorker.enqueue(tenant.id, &1.kind, &1.period_start))

      enqueued =
        all_enqueued(worker: DigestWorker)
        |> Enum.filter(&(&1.args["tenant_id"] == tenant.id))

      assert length(enqueued) == 2
      assert Enum.count(enqueued, &(&1.args["digest_kind"] == "daily")) == 1
      assert Enum.count(enqueued, &(&1.args["digest_kind"] == "weekly")) == 1
    end
  end
end
