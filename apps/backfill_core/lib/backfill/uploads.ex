# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Uploads do
  @moduledoc """
  Upload session orchestration for stored files.

  This module backs document extraction and attachment tracking. CSV/IIF import
  preview, validation, and commit flows have been removed.

  Writes require an explicit actor. Trusted background callers may explicitly
  pass `Backfill.Actor.system()`; user-facing callers must pass their user actor.
  """

  alias Backfill.Actor
  alias Backfill.Domains.Import
  alias Backfill.Resources.Upload
  alias Backfill.Storage
  alias Backfill.StoragePath
  alias Backfill.Uploads.TempFiles

  def create_session!(tenant, attrs, opts \\ []) do
    filename = Map.get(attrs, "filename") || Map.get(attrs, :filename) || "upload"
    content_type = Map.get(attrs, "content_type") || Map.get(attrs, :content_type)
    meta = Map.get(attrs, "meta") || Map.get(attrs, :meta) || %{}
    actor = Keyword.get(opts, :actor)

    Import.create_upload!(
      %{tenant_id: tenant.id, filename: filename, content_type: content_type, meta: meta},
      mutation_opts(tenant, actor)
    )
  end

  @doc "Track an attachment already stored by a document editor."
  def track_attachment(tenant, actor, attrs, storage_key, size) do
    opts = mutation_opts(tenant, actor)

    tenant
    |> create_session!(attrs, actor: actor)
    |> Import.mark_upload_uploaded!(%{byte_size: size, storage_path: storage_key}, opts)
    |> Import.mark_upload_committed!(%{}, opts)
  rescue
    # The attachment has already been saved. Tracking is best effort.
    _ -> :ok
  end

  def store_blob!(tenant, %Upload{} = upload, blob, opts \\ []) when is_binary(blob) do
    actor = Keyword.get(opts, :actor)
    mutation_opts = mutation_opts(tenant, actor)

    unless upload.tenant_id == tenant.id &&
             Ash.can?({upload, :mark_uploaded}, actor, tenant: tenant.id, maybe_is: false) do
      raise Ash.Error.Forbidden
    end

    {:ok, key} = Storage.put_upload(tenant.id, upload.id, upload.filename, blob)

    sha256 = :crypto.hash(:sha256, blob) |> Base.encode16(case: :lower)
    byte_size = byte_size(blob)

    Import.mark_upload_uploaded!(
      upload,
      %{storage_path: key, sha256: sha256, byte_size: byte_size},
      mutation_opts
    )
  end

  @doc """
  Runs a callback with a local upload path. Cloud downloads are private managed
  copies removed when the callback returns, raises, or its process terminates.
  Existing local stored files are borrowed and never removed by this function.
  """
  def with_blob(%Upload{storage_path: key}, fun), do: with_blob(key, fun)

  def with_blob(storage_key, fun) when is_binary(storage_key) and is_function(fun, 1) do
    cond do
      Path.type(storage_key) == :absolute ->
        fun.(storage_key)

      local_storage?() ->
        base = Application.get_env(:backfill_core, :local_storage_path, "priv/static/uploads")
        bucket = System.get_env("STORAGE_BUCKET", "backfill-storage-dev")
        {:ok, path} = StoragePath.resolve(base, [bucket, storage_key])
        fun.(path)

      true ->
        case Storage.get_upload(storage_key) do
          {:ok, data} -> TempFiles.with_file(data, fun)
          {:error, reason} -> raise "Failed to fetch upload blob: #{inspect(reason)}"
        end
    end
  end

  defp local_storage? do
    Application.get_env(:backfill_core, :storage_backend, :local) == :local
  end

  defp mutation_opts(%{id: tenant_id}, %Actor{is_system_admin: true} = actor),
    do: [tenant: tenant_id, actor: actor, authorize?: true]

  defp mutation_opts(%{id: tenant_id}, %Actor{tenant: %{id: tenant_id}} = actor),
    do: [tenant: tenant_id, actor: actor, authorize?: true]

  defp mutation_opts(_tenant, _actor), do: raise(Ash.Error.Forbidden)
end
