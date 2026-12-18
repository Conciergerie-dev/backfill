# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.TenantDeletionCleanupWorker do
  @moduledoc "Retries company storage erasure without expiring its durable manifest."
  use Oban.Worker, queue: :default, max_attempts: 20, tags: ["privacy", "cleanup"]

  import Ecto.Query

  alias Backfill.Privacy.DeletionManifest
  alias Backfill.{Repo, Storage, Tenants}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"deletion_id" => id, "scope_id" => tenant_id}}) do
    Repo.with_tenant(tenant_id, fn ->
      manifest =
        Repo.one(
          from(m in DeletionManifest,
            where: m.id == ^id and m.tenant_id == ^tenant_id,
            lock: "FOR UPDATE"
          )
        )

      cleanup_manifest(manifest, tenant_id)
    end)
  end

  # Daily reconciliation recovers manifests whose original job was discarded or lost.
  def perform(%Oban.Job{args: args}) when map_size(args) == 0 do
    Repo.with_cross_tenant_lookup(fn ->
      Enum.each(Repo.all(DeletionManifest), fn manifest ->
        %{deletion_id: manifest.id, scope_id: manifest.tenant_id}
        |> new(unique: [period: 86_400, fields: [:worker, :args]])
        |> Oban.insert!()
      end)
    end)

    :ok
  end

  defp cleanup_manifest(nil, _tenant_id), do: :ok

  defp cleanup_manifest(%DeletionManifest{kind: "files"} = manifest, tenant_id) do
    result = Storage.delete_private_uploads(tenant_id, manifest.storage_keys, manifest.storage)
    finish_cleanup(manifest, result)
  end

  defp cleanup_manifest(%DeletionManifest{kind: "company"} = manifest, tenant_id) do
    case Tenants.get_tenant(tenant_id) do
      {:error, :not_found} ->
        result =
          with :ok <- Storage.delete_tenant_files(tenant_id, manifest.storage),
               do: delete_exports(manifest)

        finish_cleanup(manifest, result)

      {:ok, _} ->
        {:cancel, :tenant_still_exists}
    end
  end

  defp finish_cleanup(manifest, :ok) do
    Repo.delete!(manifest)
    :ok
  end

  defp finish_cleanup(_manifest, {:error, _}), do: {:snooze, 300}

  defp delete_exports(manifest) do
    locations =
      Map.get_lazy(manifest.storage, "export_root_locations", fn ->
        Enum.map(manifest.export_roots, &%{"root" => &1, "identity" => nil})
      end)

    pending =
      Enum.reject(locations, fn %{"root" => root, "identity" => identity} ->
        with :ok <- Storage.verify_directory_identity(root, identity),
             :ok <- delete_tenant_directory(root, manifest.tenant_id) do
          true
        else
          _ -> false
        end
      end)

    if pending == [] do
      :ok
    else
      # A single path can refer to multiple retired volumes. Persist each completed
      # volume independently so restoring the next one can make forward progress.
      manifest
      |> Ecto.Changeset.change(
        storage: Map.put(manifest.storage, "export_root_locations", pending)
      )
      |> Repo.update!()

      {:error, :export_cleanup_unavailable}
    end
  end

  # A root that does not exist holds nothing to erase. Resolving it would still walk its
  # ancestors, and a symlinked one (`/tmp` on macOS) is refused: the cleanup never finished.
  defp delete_tenant_directory(root, tenant_id) do
    if Storage.directory_identity(root) == %{"state" => "absent_empty"},
      do: :ok,
      else: Storage.delete_tenant_directory(root, [tenant_id])
  end
end
