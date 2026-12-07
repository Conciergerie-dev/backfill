# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Helpers.ActivityHelpers do
  @moduledoc """
  Shared helper for loading the merged activity timeline in canonical LiveViews.

  Call `load_activity_timeline/3` when the "activity" tab is selected to lazy-load
  both audit events and canonical versions, then merge them into a single timeline.
  """

  require Ash.Query
  require Logger

  alias Backfill.Audit.ActivityTimeline
  alias Backfill.Domains.Platform

  def open_activity(socket, resource_type, resource_id) do
    {:noreply,
     socket
     |> load_activity_timeline(resource_type, resource_id)
     |> Phoenix.Component.assign(:active_tab, "activity")}
  end

  @doc """
  Loads audit events and canonical versions for a record, merges them into
  a timeline, and assigns to `@activity_timeline` on the socket.
  """
  def load_activity_timeline(socket, resource_type, resource_id, opts \\ []) do
    tenant_id = socket.assigns.tenant.id
    actor = socket.assigns[:actor]
    ash_opts = ash_opts(tenant_id, actor)

    audit_events =
      case Platform.list_audit_logs_for_resource(resource_type, resource_id, ash_opts) do
        {:ok, events} ->
          events

        {:error, reason} ->
          Logger.warning(
            "Failed to load audit events for #{resource_type}/#{resource_id}: #{inspect(reason)}"
          )

          []
      end

    versions = versions_for_activity(socket, resource_id, tenant_id, actor, opts)

    timeline = ActivityTimeline.build(audit_events, versions)
    Phoenix.Component.assign(socket, :activity_timeline, timeline)
  end

  defp versions_for_activity(socket, resource_id, tenant_id, actor, opts) do
    cond do
      Keyword.has_key?(opts, :versions) ->
        Keyword.fetch!(opts, :versions)

      is_list(socket.assigns[:versions]) ->
        socket.assigns.versions

      true ->
        load_versions(resource_id, tenant_id, actor)
    end
  end

  defp load_versions(resource_id, tenant_id, actor) do
    Backfill.Resources.CanonicalVersion
    |> Ash.Query.for_read(:read)
    |> Ash.Query.filter(document_id == ^resource_id)
    |> Ash.Query.sort(inserted_at: :desc)
    |> Ash.read(ash_opts(tenant_id, actor))
    |> case do
      {:ok, versions} ->
        versions

      {:error, reason} ->
        Logger.warning("Failed to load canonical versions for #{resource_id}: #{inspect(reason)}")
        []
    end
  end

  defp ash_opts(tenant_id, nil), do: [tenant: tenant_id, authorize?: false]
  defp ash_opts(tenant_id, actor), do: [tenant: tenant_id, actor: actor]
end
