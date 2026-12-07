# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbox.TaskResolution do
  @moduledoc """
  Keeps inbox task terminal transitions in sync with their source records.
  """

  alias Backfill.Actor
  alias Backfill.Domains.Inbox
  alias Backfill.Quarantine
  alias Backfill.Repo
  alias Backfill.Resources.Inbox.Task

  require Logger

  def resolve(%Task{} = task, params, opts) do
    tenant_id = Keyword.fetch!(opts, :tenant)
    actor = Keyword.get(opts, :actor)

    with {:ok, current_task} <- Inbox.get_task(task.id, inbox_opts(tenant_id, actor)) do
      case source_quarantine(current_task, tenant_id, actor) do
        {:ok, quarantine_record} ->
          resolve_task_and_source(current_task, params, quarantine_record, tenant_id, actor)

        _ ->
          Inbox.resolve_task(current_task, params, inbox_opts(tenant_id, actor))
      end
    end
  end

  def dismiss(%Task{} = task, params, opts) do
    tenant_id = Keyword.fetch!(opts, :tenant)
    actor = Keyword.get(opts, :actor)

    with {:ok, current_task} <- Inbox.get_task(task.id, inbox_opts(tenant_id, actor)) do
      case source_quarantine(current_task, tenant_id, actor) do
        {:ok, quarantine_record} ->
          dismiss_task_and_source(current_task, params, quarantine_record, tenant_id, actor)

        _ ->
          Inbox.dismiss_task(current_task, params, inbox_opts(tenant_id, actor))
      end
    end
  end

  defp resolve_task_and_source(task, params, quarantine_record, tenant_id, actor) do
    Repo.transaction(fn ->
      Repo.put_tenant(tenant_id)

      with {:ok, resolved_task} <-
             Inbox.resolve_task(task, params, inbox_opts(tenant_id, actor)),
           {:ok, _record} <-
             Quarantine.resolve!(
               quarantine_record,
               %{
                 resolved_by: "inbox",
                 resolution: params[:resolution_notes] || "Resolved via inbox"
               },
               actor: actor,
               sync_inbox_task?: false
             ) do
        {:ok, resolved_task}
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> Repo.unwrap_transaction()
  end

  defp dismiss_task_and_source(task, params, quarantine_record, tenant_id, actor) do
    Repo.transaction(fn ->
      Repo.put_tenant(tenant_id)

      with {:ok, dismissed_task} <-
             Inbox.dismiss_task(task, params, inbox_opts(tenant_id, actor)),
           {:ok, _record} <-
             Quarantine.mark_failed!(
               quarantine_record,
               %{
                 resolved_by: "inbox",
                 resolution: params[:resolution_notes] || "Dismissed via inbox"
               },
               actor: actor,
               sync_inbox_task?: false
             ) do
        {:ok, dismissed_task}
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> Repo.unwrap_transaction()
  end

  defp source_quarantine(
         %{task_type: :import_error, source_type: "quarantine_record", source_id: id},
         tenant_id,
         actor
       )
       when is_binary(id) do
    {:ok, Quarantine.get!(id, tenant: tenant_id, actor: actor)}
  rescue
    error ->
      Logger.warning("Failed to load quarantine source #{id}: #{Exception.message(error)}")
      {:error, :not_found}
  end

  defp source_quarantine(%{task_type: :import_error, metadata: metadata}, tenant_id, actor)
       when is_map(metadata) do
    case metadata["quarantine_id"] || metadata[:quarantine_id] || metadata["quarantine_record_id"] ||
           metadata[:quarantine_record_id] do
      id when is_binary(id) ->
        {:ok, Quarantine.get!(id, tenant: tenant_id, actor: actor)}

      _ ->
        {:error, :no_source}
    end
  rescue
    error ->
      Logger.warning(
        "Failed to load quarantine source from metadata: #{Exception.message(error)}"
      )

      {:error, :not_found}
  end

  defp source_quarantine(_task, _tenant_id, _actor), do: {:error, :no_source}

  defp inbox_opts(tenant_id, nil), do: [tenant: tenant_id, authorize?: false]
  defp inbox_opts(tenant_id, actor), do: [tenant: tenant_id, actor: actor]

  def params_for_actor(actor, extras \\ %{}) do
    case Actor.user_id(actor) do
      nil -> extras
      user_id -> Map.put(extras, :resolved_by_id, user_id)
    end
  end
end
