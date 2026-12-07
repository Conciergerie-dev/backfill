# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Changes.RetainCsvExportLocation do
  @moduledoc "Keeps expiration work durable when a CSV destination moves or is removed."
  use Ash.Resource.Change

  import Ecto.Query

  alias Ash.Changeset
  alias Backfill.Domains.Platform
  alias Backfill.Repo
  alias Backfill.Resources.Tenant
  alias Backfill.Workers.CsvExportCleanupWorker

  @impl true
  def change(changeset, _opts, _context) do
    Changeset.before_action(changeset, fn changeset ->
      if Changeset.get_attribute(changeset, :destination_type) == "csv_export" do
        retain_previous_location(changeset)
      else
        changeset
      end
    end)
  end

  defp retain_previous_location(changeset) do
    tenant_id = Changeset.get_attribute(changeset, :tenant_id)

    Repo.with_tenant(tenant_id, fn ->
      # The action transaction holds this lock until the destination and cleanup
      # job both commit. Company deletion takes the same lock before capturing roots.
      case Repo.one(from(t in Tenant, where: t.id == ^tenant_id, lock: "FOR UPDATE")) do
        nil ->
          Changeset.add_error(changeset, "Could not preserve export cleanup")

        _tenant ->
          previous =
            Platform.list_all_destinations!(
              tenant: tenant_id,
              authorize?: false,
              query: [filter: [destination_type: "csv_export"]]
            )
            |> List.first()

          preserve_location(changeset, previous)
      end
    end)
  end

  defp preserve_location(changeset, nil), do: changeset

  defp preserve_location(changeset, previous) do
    # Reload the persisted config even when the caller supplied a stale struct.
    config =
      case Changeset.fetch_change(changeset, :config) do
        {:ok, config} -> config || %{}
        :error -> previous.config
      end

    if changeset.action_type == :destroy || previous.config["base_dir"] != config["base_dir"] do
      case CsvExportCleanupWorker.retain_location(previous.tenant_id, previous.config) do
        :ok -> changeset
        {:ok, _job} -> changeset
        {:error, _} -> Changeset.add_error(changeset, "Could not preserve export cleanup")
      end
    else
      changeset
    end
  end
end
