# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.DigestWorker do
  @moduledoc """
  Builds and sends tenant notification digests.
  """
  use Oban.Worker,
    queue: :email,
    max_attempts: 3,
    unique: [keys: [:tenant_id, :digest_kind, :period_start], period: :infinity],
    tags: ["email", "digest"]

  require Ash.Query
  require Logger
  import Ecto.Query

  alias Backfill.{Accounts, Emails, MailDelivery, NotificationPreferences}
  alias Backfill.Domains.Notifications, as: NotificationsDomain
  alias Backfill.NotificationDigests
  alias Backfill.Repo
  alias Backfill.Resources.{DigestRecipientSend, Tenant, TenantUser}

  def enqueue(tenant_id, digest_kind, %Date{} = period_start) do
    args = %{
      "tenant_id" => tenant_id,
      "digest_kind" => to_string(digest_kind),
      "period_start" => Date.to_iso8601(period_start)
    }

    args
    |> new(meta: %{tenant_id: tenant_id})
    |> Oban.insert()
  end

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{
          "tenant_id" => tenant_id,
          "digest_kind" => digest_kind,
          "period_start" => period_start
        }
      }) do
    with {:ok, kind} <- NotificationDigests.normalize_kind(digest_kind),
         {:ok, period_start} <- Date.from_iso8601(period_start),
         {:ok, tenant} <- load_tenant(tenant_id),
         :ok <- ensure_tenant_enabled(tenant, kind),
         :ok <- ensure_not_sent(tenant_id, kind, period_start),
         {:ok, digest} <- build_non_empty_digest(tenant, kind, period_start),
         :ok <- deliver_digest(tenant, digest) do
      record_send(tenant_id, kind, period_start)
    end
  end

  defp load_tenant(tenant_id) do
    Tenant
    |> Ash.Query.for_read(:read, %{}, tenant: tenant_id, authorize?: false)
    |> Ash.Query.filter(id == ^tenant_id)
    |> Ash.read_one()
    |> case do
      {:ok, nil} -> {:cancel, :tenant_not_found}
      {:ok, tenant} -> {:ok, tenant}
      error -> error
    end
  end

  defp ensure_tenant_enabled(tenant, kind) do
    if NotificationDigests.enabled?(tenant, kind) do
      :ok
    else
      {:cancel, {:digest_disabled, kind}}
    end
  end

  defp build_non_empty_digest(tenant, kind, period_start) do
    digest = NotificationDigests.build(tenant, kind, period_start)

    if digest.empty? do
      {:cancel, :empty_digest}
    else
      {:ok, digest}
    end
  end

  defp ensure_not_sent(tenant_id, kind, period_start) do
    case NotificationsDomain.get_digest_send(tenant_id, kind, period_start,
           tenant: tenant_id,
           authorize?: false
         ) do
      {:ok, _send} ->
        {:cancel, :digest_already_sent}

      {:error, reason} when is_struct(reason, Ash.Error.Invalid) ->
        if not_found_error?(reason), do: :ok, else: {:error, reason}
    end
  end

  defp record_send(tenant_id, kind, period_start) do
    case NotificationsDomain.create_digest_send(
           %{tenant_id: tenant_id, digest_kind: kind, period_start: period_start},
           tenant: tenant_id,
           authorize?: false,
           upsert?: true,
           upsert_identity: :unique_tenant_digest_period
         ) do
      {:ok, _send} ->
        :ok

      {:error, reason} ->
        Logger.error("Failed to reserve digest send",
          tenant_id: tenant_id,
          digest_kind: kind,
          period_start: period_start,
          reason: inspect(reason)
        )

        {:error, reason}
    end
  end

  defp not_found_error?(%Ash.Error.Invalid{errors: errors}) do
    Enum.any?(errors, &match?(%Ash.Error.Query.NotFound{}, &1))
  end

  defp deliver_digest(%Tenant{id: tenant_id} = tenant, digest) do
    category = digest_category(digest.kind)
    users_by_id = accepted_digest_users(tenant_id)

    users_by_id
    |> Enum.reduce([], fn {user_id, user}, failures ->
      case maybe_deliver_digest_email(tenant, user_id, user, category, digest) do
        :ok -> failures
        {:error, reason} -> [{user_id, reason} | failures]
      end
    end)
    |> case do
      [] -> :ok
      failures -> {:error, {:digest_delivery_failed, Enum.reverse(failures)}}
    end
  end

  defp accepted_digest_users(tenant_id) do
    tenant_users =
      TenantUser
      |> Ash.Query.for_read(:for_tenant, %{tenant_id: tenant_id}, authorize?: false)
      |> Ash.Query.filter(invite_status == :accepted and not is_nil(user_id))
      |> Ash.Query.select([:user_id])
      |> Ash.read!(tenant: tenant_id)

    user_ids = Enum.map(tenant_users, & &1.user_id)

    user_ids
    |> Accounts.get_users_by_ids()
    |> Map.new(fn user -> {user.id, user} end)
  end

  defp deliver_digest_email(%Tenant{id: tenant_id} = tenant, user, category, digest) do
    email =
      Emails.digest_notification(user.email, %{
        type: digest.type,
        title: digest.title,
        body: digest.body,
        link: digest.link,
        first_name: user.first_name,
        tenant_name: tenant.name,
        app_url: NotificationPreferences.base_url(),
        email_category: category,
        metadata: digest.metadata,
        unsubscribe_url: NotificationPreferences.unsubscribe_url(tenant_id, user.id, category)
      })

    case MailDelivery.deliver(email) do
      {:ok, _metadata} ->
        Logger.info("Digest email sent",
          tenant_id: tenant_id,
          user_id: user.id,
          digest_kind: digest.kind,
          period_start: digest.metadata.period_start
        )

        :ok

      {:error, reason} ->
        Logger.error("Failed to send digest email",
          tenant_id: tenant_id,
          user_id: user.id,
          digest_kind: digest.kind,
          period_start: digest.metadata.period_start,
          reason: inspect(reason)
        )

        {:error, reason}
    end
  end

  defp maybe_deliver_digest_email(
         %Tenant{id: tenant_id} = tenant,
         user_id,
         user,
         category,
         digest
       ) do
    # Commit each successful recipient independently. A later provider failure
    # must not erase earlier delivery receipts. The lock also serializes duplicate
    # jobs for the same recipient and period across nodes.
    Repo.with_tenant(tenant_id, fn ->
      key = "digest:#{digest.kind}:#{digest.metadata.period_start}:#{user_id}"
      Repo.advisory_xact_lock(tenant_id, key)

      sent? =
        Repo.exists?(
          from(s in DigestRecipientSend,
            where:
              s.tenant_id == ^tenant_id and s.user_id == ^user_id and
                s.digest_kind == ^digest.kind and s.period_start == ^digest.metadata.period_start
          )
        )

      cond do
        sent? -> :ok
        not NotificationPreferences.email_enabled?(tenant_id, user_id, category) -> :ok
        true -> deliver_and_record(tenant, user, category, digest)
      end
    end)
  end

  defp deliver_and_record(tenant, user, category, digest) do
    with :ok <- deliver_digest_email(tenant, user, category, digest),
         {:ok, _receipt} <-
           NotificationsDomain.create_digest_recipient_send(
             %{
               tenant_id: tenant.id,
               user_id: user.id,
               digest_kind: digest.kind,
               period_start: digest.metadata.period_start
             },
             tenant: tenant.id,
             authorize?: false
           ) do
      :ok
    end
  end

  defp digest_category(:daily), do: :digest_daily
  defp digest_category(:weekly), do: :digest_weekly
end
