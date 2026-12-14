# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbox.DocumentExtractionRetry do
  @moduledoc "Authorizes a document extraction retry before atomically starting and enqueuing."

  import Ecto.Query

  alias Backfill.Accounts.User
  alias Backfill.Actor
  alias Backfill.DocumentExtractor
  alias Backfill.Domains.Inbox
  alias Backfill.Permissions
  alias Backfill.Repo
  alias Backfill.Resources.Inbox.Task
  alias Backfill.Resources.{TenantUser, Upload}
  alias Backfill.TenantContext
  alias Backfill.Workers.DocumentExtractionWorker

  @doc """
  Retries an existing upload using the user's current tenant membership and permissions.

  Fork: an open review already extracted can be read again (`"reread"` job); its values stay
  in place until the new reading succeeds.
  """
  def enqueue(
        %{id: tenant_id} = tenant,
        task_id,
        %Actor{
          tenant: %{id: tenant_id},
          user: %{id: user_id},
          tenant_user: %{id: membership_id, user_id: user_id, tenant_id: tenant_id}
        } = actor
      )
      when is_binary(task_id) and is_binary(user_id) and is_binary(membership_id) do
    TenantContext.with(tenant_id, fn ->
      Repo.transact(fn ->
        Repo.put_tenant(tenant_id)
        enqueue_locked(tenant, task_id, actor)
      end)
    end)
  end

  def enqueue(_tenant, _task_id, _actor), do: {:error, :forbidden}

  defp enqueue_locked(tenant, task_id, actor) do
    # The worker refreshes this exact review; dismissing it would prevent completion.
    with {:ok, actor} <- current_actor(actor),
         {:ok, task, upload} <- retry_source(tenant.id, task_id),
         :ok <- if(DocumentExtractor.configured?(), do: :ok, else: {:error, :not_configured}),
         {:ok, _task} <- Inbox.start_task(task, tenant: tenant.id, actor: actor) do
      %{upload_id: upload.id, tenant_id: tenant.id}
      |> Map.merge(if upload.status == :committed, do: %{reread: true}, else: %{})
      |> DocumentExtractionWorker.new(meta: %{tenant_id: tenant.id, tenant_name: tenant.name})
      |> Oban.insert()
    end
  end

  defp current_actor(actor) do
    with %User{} = user <-
           User
           |> where([row], row.id == ^actor.user.id and is_nil(row.deactivated_at))
           |> lock("FOR SHARE")
           |> Repo.one(),
         %TenantUser{} = membership <-
           TenantUser
           |> where(
             [row],
             row.id == ^actor.tenant_user.id and row.user_id == ^user.id and
               row.tenant_id == ^actor.tenant.id and row.invite_status == :accepted
           )
           |> lock("FOR SHARE")
           |> Repo.one() do
      current = %{
        actor
        | user: user,
          tenant_user: membership,
          role: membership.role,
          is_system_admin: false
      }

      if Permissions.has_permission?(current, "finance:write"),
        do: {:ok, current},
        else: {:error, :forbidden}
    else
      nil -> {:error, :forbidden}
    end
  end

  defp retry_source(tenant_id, task_id) do
    with %Task{task_type: :document_review, source_type: "upload"} = task <-
           Task
           |> where(
             [row],
             row.id == ^task_id and row.tenant_id == ^tenant_id and
               row.status in [:open, :in_progress]
           )
           |> lock("FOR UPDATE")
           |> Repo.one(),
         %{"upload_id" => upload_id} when is_binary(upload_id) and upload_id == task.source_id <-
           task.metadata,
         statuses = retryable_statuses(task.metadata),
         %Upload{} = upload <-
           Upload
           |> where(
             [row],
             row.id == ^upload_id and row.tenant_id == ^tenant_id and
               row.status in ^statuses
           )
           |> lock("FOR SHARE")
           |> Repo.one() do
      {:ok, task, upload}
    else
      _ -> {:error, :invalid_retry_source}
    end
  end

  defp retryable_statuses(%{"extraction_failed" => true}), do: [:pending, :uploaded, :failed]
  defp retryable_statuses(_extracted), do: [:committed]
end
