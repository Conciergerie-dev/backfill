# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.CsvExportDownloadController do
  use BackfillWeb, :controller

  alias Backfill.Connectors.Csv.Exports
  alias BackfillWeb.DownloadHeaders
  alias BackfillWeb.ExportPath

  plug(BackfillWeb.Plugs.RequireScope, scope: "finance:read")

  # ExportPath canonicalizes the existing file and enforces the configured export root.
  # sobelow_skip ["Traversal.SendFile"]
  def show(conn, %{"export_id" => export_id, "tenant_id" => tenant_id}) do
    with :ok <- validate_uuid(export_id),
         :ok <- validate_uuid(tenant_id),
         :ok <- validate_tenant_match(conn, tenant_id),
         file_path when is_binary(file_path) <-
           Exports.find_existing_file_path(tenant_id, export_id),
         {:ok, file_path} <- ExportPath.validate_existing_file(file_path) do
      filename = Path.basename(file_path)

      conn
      |> put_resp_header("connection", "close")
      |> put_resp_content_type("text/csv")
      |> put_resp_header(
        "content-disposition",
        DownloadHeaders.content_disposition("attachment", filename)
      )
      |> send_file(200, file_path)
    else
      nil ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "export not found"})

      :not_found ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "export not ready"})

      {:error, :invalid_export_path} ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "export not found"})

      {:error, :tenant_mismatch} ->
        conn
        |> put_status(:forbidden)
        |> json(%{error: "tenant mismatch"})

      {:error, message} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: message})
    end
  end

  def show(conn, _params) do
    conn
    |> put_status(:unprocessable_entity)
    |> json(%{error: "missing tenant_id"})
  end

  defp validate_uuid(value) when is_binary(value) do
    case Ecto.UUID.cast(value) do
      {:ok, _} -> :ok
      :error -> {:error, "invalid UUID"}
    end
  end

  defp validate_uuid(_), do: {:error, "invalid UUID"}

  defp validate_tenant_match(conn, tenant_id) do
    if authenticated_tenant_id(conn) == tenant_id do
      :ok
    else
      {:error, :tenant_mismatch}
    end
  end

  defp authenticated_tenant_id(%{assigns: %{current_tenant_id: tenant_id}})
       when is_binary(tenant_id),
       do: tenant_id

  defp authenticated_tenant_id(%{assigns: %{current_tenant: %{id: tenant_id}}})
       when is_binary(tenant_id),
       do: tenant_id

  defp authenticated_tenant_id(_conn), do: nil
end
