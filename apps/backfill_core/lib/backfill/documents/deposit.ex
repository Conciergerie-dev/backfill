# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.Deposit do
  @moduledoc """
  Deposits a document for extraction on behalf of an API client, idempotently on the
  client's external reference.
  """

  import Ecto.Query

  alias Backfill.Actor
  alias Backfill.DocumentExtractor
  alias Backfill.Domains.Import
  alias Backfill.Permissions
  alias Backfill.Repo
  alias Backfill.Resources.Upload
  alias Backfill.Storage
  alias Backfill.Workers.DocumentExtractionWorker

  @type attrs :: %{
          required(:filename) => String.t(),
          required(:content_type) => String.t(),
          required(:content) => binary(),
          required(:external_reference) => String.t(),
          optional(:document_type_hint) => String.t() | nil,
          optional(:source) => map() | nil
        }

  @spec deposit(map(), attrs(), Backfill.Actor.t()) ::
          {:created, Upload.t()} | {:existing, Upload.t()} | {:error, term()}
  def deposit(tenant, attrs, actor) do
    cond do
      not authorized?(tenant, actor) ->
        {:error, :forbidden}

      upload = get_by_external_reference(tenant, attrs.external_reference) ->
        existing(tenant, upload, attrs, actor)

      not DocumentExtractor.configured?() ->
        {:error, :extraction_unavailable}

      true ->
        create(tenant, attrs, actor)
    end
  end

  defp authorized?(tenant, %Actor{} = actor),
    do: Permissions.permitted_in_tenant?(actor, tenant.id, "documents:write")

  defp authorized?(_tenant, _actor), do: false

  @spec get_by_external_reference(map(), String.t()) :: Upload.t() | nil
  def get_by_external_reference(tenant, reference) when is_binary(reference) do
    Repo.with_tenant(tenant.id, fn ->
      Upload
      |> where(
        [upload],
        upload.tenant_id == ^tenant.id and
          fragment("?->>'external_reference' = ?", upload.meta, ^reference)
      )
      |> Repo.one()
    end)
  end

  @doc "A deposited document of this tenant by its upload id, nil otherwise."
  @spec get(map(), String.t()) :: Upload.t() | nil
  def get(tenant, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        Repo.with_tenant(tenant.id, fn ->
          Upload
          |> where(
            [upload],
            upload.tenant_id == ^tenant.id and upload.id == ^id and
              fragment("(?->>'external_reference') IS NOT NULL", upload.meta)
          )
          |> Repo.one()
        end)

      :error ->
        nil
    end
  end

  defp create(tenant, attrs, actor) do
    meta =
      %{"upload_type" => "document_extraction", "external_reference" => attrs.external_reference}
      |> put_present("source", Map.get(attrs, :source))

    case insert(tenant, attrs, meta, write_opts(tenant, actor)) do
      {:ok, upload} ->
        with {:ok, upload} <- store_and_enqueue(tenant, upload, attrs, actor) do
          {:created, upload}
        end

      {:error, _reason} = error ->
        # The unique index on the reference settles concurrent deposits: the loser reads the winner.
        case get_by_external_reference(tenant, attrs.external_reference) do
          %Upload{} = upload -> existing(tenant, upload, attrs, actor)
          nil -> error
        end
    end
  end

  # A deposit interrupted before its file was stored is completed by the next one.
  defp existing(tenant, %Upload{status: :pending, storage_path: nil} = upload, attrs, actor) do
    if DocumentExtractor.configured?() do
      with {:ok, upload} <- store_and_enqueue(tenant, upload, attrs, actor),
           do: {:existing, upload}
    else
      {:error, :extraction_unavailable}
    end
  end

  defp existing(_tenant, upload, _attrs, _actor), do: {:existing, upload}

  defp store_and_enqueue(tenant, upload, attrs, actor) do
    case Storage.put_upload(tenant.id, upload.id, upload.filename, attrs.content) do
      {:ok, key} ->
        upload =
          Import.mark_upload_uploaded!(
            upload,
            %{
              storage_path: key,
              sha256: :crypto.hash(:sha256, attrs.content) |> Base.encode16(case: :lower),
              byte_size: byte_size(attrs.content)
            },
            write_opts(tenant, actor)
          )

        enqueue(tenant, upload, Map.get(attrs, :document_type_hint))
        {:ok, upload}

      {:error, _reason} ->
        {:error, :storage_unavailable}
    end
  end

  # documents:write is checked by deposit/3; the generic Upload policy would demand finance:write.
  defp write_opts(tenant, actor), do: [tenant: tenant.id, actor: actor, authorize?: false]

  defp insert(tenant, attrs, meta, opts) do
    Import.create_upload(
      %{
        tenant_id: tenant.id,
        filename: attrs.filename,
        content_type: attrs.content_type,
        meta: meta
      },
      opts
    )
  end

  defp enqueue(tenant, upload, hint) do
    %{upload_id: upload.id, tenant_id: tenant.id}
    |> put_present(:document_type_hint, hint)
    |> DocumentExtractionWorker.new(meta: %{tenant_id: tenant.id})
    |> Oban.insert!()
  end

  defp put_present(map, _key, value) when value in [nil, "", %{}], do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)
end
