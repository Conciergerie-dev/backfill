# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.StorageDownloadController do
  @moduledoc """
  Controller for serving files from storage (attachments, uploads).

  Uses signed tokens to prevent unauthorized access. Works with both
  local storage (development) and S3 (production).
  """
  use BackfillWeb, :controller

  alias Backfill.Actor
  alias Backfill.Attachments.StorageKey
  alias Backfill.Domains.Import
  alias Backfill.Storage
  alias Backfill.Tenants
  alias Backfill.TokenSalts
  alias Backfill.Uploads.PrivateAccess
  alias BackfillWeb.DownloadHeaders
  alias BackfillWeb.Plugs.UserAuth

  @max_age_seconds 60 * 60

  @doc """
  Download an attachment file.
  """
  # Signed tokens scope storage access; MIME and disposition values are allowlisted/sanitized.
  # sobelow_skip ["XSS.ContentType", "XSS.SendResp"]
  def attachment(conn, %{"token" => token}) do
    with {:ok, token_data} <-
           Phoenix.Token.verify(BackfillWeb.Endpoint, token_salt(), token,
             max_age: @max_age_seconds
           ),
         :ok <- validate_attachment_token(token_data),
         {:ok, _tenant} <- Tenants.get_tenant(token_data.tenant_id),
         {:ok, data} <- Storage.get_attachment(token_data.key) do
      filename = token_data[:filename] || Path.basename(token_data.key)

      content_type =
        DownloadHeaders.content_type(token_data[:content_type] || "application/octet-stream")

      conn
      |> put_resp_content_type(content_type)
      |> put_resp_header(
        "content-disposition",
        DownloadHeaders.content_disposition("attachment", filename)
      )
      |> send_resp(200, data)
    else
      {:error, :expired} ->
        conn |> put_status(:forbidden) |> text("Download link expired")

      {:error, :invalid} ->
        conn |> put_status(:forbidden) |> text("Invalid download link")

      {:error, _reason} ->
        conn |> put_status(:not_found) |> text("File not found")
    end
  end

  def attachment(conn, _params) do
    conn |> put_status(:unprocessable_entity) |> text("Missing token")
  end

  @doc """
  Serve an upload file inline for document preview (PDF in iframe, images in img tag).
  """
  # Signed tokens scope storage access; preview MIME and disposition values are allowlisted.
  # sobelow_skip ["XSS.ContentType", "XSS.SendResp"]
  def upload(conn, %{"token" => token}) do
    with {:ok, %{upload_id: upload_id, tenant_id: tenant_id} = data} <-
           Phoenix.Token.verify(BackfillWeb.Endpoint, token_salt(), token,
             max_age: @max_age_seconds
           ),
         {:ok, _tenant} <- Tenants.get_tenant(tenant_id),
         {:ok, upload} <- Import.get_upload(upload_id, tenant: tenant_id),
         true <- upload.status != :deleted,
         :ok <- authorize_private_upload(conn, data, upload),
         {:ok, file_data} <- Storage.get_upload(upload.storage_path) do
      {content_type, disposition} =
        preview_headers_for_content_type(
          data[:content_type] || upload.content_type || "application/octet-stream"
        )

      filename = data[:filename] || upload.filename

      conn
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_content_type(content_type)
      |> put_resp_header(
        "content-disposition",
        DownloadHeaders.content_disposition(disposition, filename)
      )
      |> send_resp(200, file_data)
    else
      {:ok, _malformed_token} ->
        conn |> put_status(:forbidden) |> text("Invalid download link")

      false ->
        conn |> put_status(:not_found) |> text("File not found")

      {:error, :expired} ->
        conn |> put_status(:forbidden) |> text("Download link expired")

      {:error, :invalid} ->
        conn |> put_status(:forbidden) |> text("Invalid download link")

      {:error, _reason} ->
        conn |> put_status(:not_found) |> text("File not found")
    end
  end

  def upload(conn, _params) do
    conn |> put_status(:unprocessable_entity) |> text("Missing token")
  end

  @doc """
  Generate a preview URL only after authorizing the persisted upload for the actor.
  Private uploads additionally require the owner's current session when downloaded.
  """
  @spec upload_preview_url(String.t(), Actor.t()) :: String.t() | nil
  def upload_preview_url(upload_id, %Actor{tenant: %{id: tenant_id}} = actor) do
    with {:ok, upload} <- Import.get_upload(upload_id, tenant: tenant_id, actor: actor),
         false <- upload.status == :deleted do
      data = %{upload_id: upload.id, tenant_id: tenant_id}

      data =
        if PrivateAccess.private?(upload),
          do: Map.put(data, :user_id, Actor.user_id(actor)),
          else: data

      token = Phoenix.Token.sign(BackfillWeb.Endpoint, token_salt(), data)
      "/downloads/uploads?token=#{token}"
    else
      _ -> nil
    end
  end

  def upload_preview_url(_, _), do: nil

  defp authorize_private_upload(conn, data, upload) do
    if PrivateAccess.private?(upload) do
      with {:ok, user, tenant, membership, _token} <-
             UserAuth.authenticate_session(get_session(conn)),
           true <- tenant.id == data.tenant_id and user.id == data[:user_id],
           {:ok, _upload} <-
             Import.get_upload(upload.id,
               tenant: tenant.id,
               actor: Actor.new(user, tenant, membership)
             ) do
        :ok
      else
        _ -> {:error, :invalid}
      end
    else
      :ok
    end
  end

  @doc """
  Generate a signed download URL for an attachment owned by the authenticated tenant.

  The tenant must come from the caller's authenticated context, never from the key.
  """
  @spec attachment_download_url(String.t(), String.t(), String.t() | nil, String.t() | nil) ::
          String.t() | nil
  def attachment_download_url(key, tenant_id, filename \\ nil, content_type \\ nil) do
    if StorageKey.belongs_to_tenant?(key, tenant_id) do
      data = %{key: key, tenant_id: tenant_id}
      data = if filename, do: Map.put(data, :filename, filename), else: data
      data = if content_type, do: Map.put(data, :content_type, content_type), else: data

      token = Phoenix.Token.sign(BackfillWeb.Endpoint, token_salt(), data)
      "/downloads/attachments?token=#{token}"
    end
  end

  defp validate_attachment_token(%{key: key, tenant_id: tenant_id})
       when is_binary(key) and is_binary(tenant_id) do
    if StorageKey.belongs_to_tenant?(key, tenant_id) do
      :ok
    else
      {:error, :invalid}
    end
  end

  defp validate_attachment_token(_token_data), do: {:error, :invalid}

  @doc false
  def preview_headers_for_content_type(content_type),
    do: DownloadHeaders.preview(content_type)

  defp token_salt, do: TokenSalts.salt!(:storage_download)
end
