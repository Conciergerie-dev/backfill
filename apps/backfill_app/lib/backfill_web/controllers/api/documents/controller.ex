# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Documents.Controller do
  @moduledoc """
  API controller for documents deposited for extraction (fork of Backfill).

  A document lands in the inbox as an upload; the extraction worker turns it into a
  review task. Deposits are idempotent on the client's `external_reference`.
  """
  use BackfillWeb, :controller

  plug(
    BackfillWeb.Plugs.RequireScope,
    [scope: "documents:write"] when action in [:create, :approve]
  )

  plug(
    BackfillWeb.Plugs.RequireScope,
    [scopes: ["documents:write", "finance:read"]] when action in [:show, :index, :content]
  )

  plug(BackfillWeb.Plugs.Idempotency)

  alias Backfill.Documents.{Approval, Deposit, QontoAttachments, Status}
  alias Backfill.Storage
  alias BackfillWeb.Api.ResponseHelpers
  alias BackfillWeb.DownloadHeaders

  @content_types ~w(application/pdf image/jpeg image/png image/webp)
  @hints ~w(invoice receipt quote)
  # Base64 of this many bytes stays under the 8 MB request parser limit.
  @max_bytes 6_000_000

  action_fallback(BackfillWeb.Api.FallbackController)

  @doc "POST /v1/documents"
  def create(conn, params) do
    case validate(params) do
      {:ok, attrs} ->
        deposit(conn, attrs)

      {:error, :document_too_large} ->
        error(
          conn,
          :request_entity_too_large,
          "document_too_large",
          "Documents are limited to #{@max_bytes} bytes"
        )

      {:error, _reason} = error ->
        error
    end
  end

  defp deposit(conn, attrs) do
    case Deposit.deposit(conn.assigns.current_tenant, attrs, conn.assigns.actor) do
      {:created, upload} ->
        render_document(conn, :created, upload)

      {:existing, upload} ->
        render_document(conn, :ok, upload)

      {:error, :extraction_unavailable} ->
        error(
          conn,
          :service_unavailable,
          "extraction_unavailable",
          "Document extraction is not configured on this server"
        )

      {:error, :storage_unavailable} ->
        error(
          conn,
          :service_unavailable,
          "storage_unavailable",
          "The document could not be stored, retry later"
        )

      {:error, :forbidden} ->
        error(conn, :forbidden, "forbidden", "This endpoint requires the documents:write scope")

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "GET /v1/documents/:id"
  def show(conn, %{"id" => id}) do
    tenant = conn.assigns.current_tenant
    render_found(conn, tenant, Deposit.get(tenant, id))
  end

  @doc """
  GET /v1/documents?source=qonto&since=<YYYY-MM-DD> lists the Qonto attachments of operations
  since that day; GET /v1/documents?external_reference=<ref> reads one deposited document.
  """
  def index(conn, %{"source" => "qonto", "since" => since}) when is_binary(since) do
    case Date.from_iso8601(since) do
      {:ok, date} ->
        tenant = conn.assigns.current_tenant

        data =
          for upload <- QontoAttachments.since(tenant.id, date) do
            upload |> found_body(tenant) |> Map.put("qonto", upload.meta["qonto"])
          end

        conn |> put_status(:ok) |> json(%{"object" => "list", "data" => data})

      {:error, _reason} ->
        {:error, {:invalid_payload, %{"since" => ["must be an ISO date"]}}}
    end
  end

  def index(conn, %{"external_reference" => reference}) when is_binary(reference) do
    tenant = conn.assigns.current_tenant
    render_found(conn, tenant, Deposit.get_by_external_reference(tenant, reference))
  end

  def index(_conn, _params),
    do: {:error, {:invalid_payload, %{"external_reference" => ["is required"]}}}

  @doc "GET /v1/documents/:id/content: the file of a Qonto attachment, under its original name"
  # Bearer API (no cookie); MIME allowlisted, nosniff, always an attachment, sanitized filename.
  # sobelow_skip ["XSS.ContentType", "XSS.SendResp"]
  def content(conn, %{"id" => id}) do
    case read_content(conn.assigns.current_tenant, id) do
      {:ok, %{filename: filename, content_type: content_type, data: data}} ->
        # Same headers as attachment downloads: never rendered inline by a browser.
        conn
        |> put_resp_content_type(DownloadHeaders.content_type(content_type), nil)
        |> put_resp_header("x-content-type-options", "nosniff")
        |> put_resp_header(
          "content-disposition",
          DownloadHeaders.content_disposition("attachment", filename)
        )
        |> send_resp(:ok, data)

      :error ->
        error(conn, :not_found, "not_found", "Document not found")
    end
  end

  defp read_content(tenant, id) do
    with %{storage_path: path} = upload when is_binary(path) <-
           QontoAttachments.get(tenant.id, id),
         {:ok, data} <- Storage.get_upload(path) do
      {:ok, %{filename: upload.filename, content_type: upload.content_type, data: data}}
    else
      _missing -> :error
    end
  end

  @doc "POST /v1/documents/:id/approve"
  def approve(conn, %{"id" => id}) do
    tenant = conn.assigns.current_tenant

    case Deposit.get(tenant, id) do
      nil -> error(conn, :not_found, "not_found", "Document not found")
      upload -> approve_upload(conn, tenant, upload)
    end
  end

  defp approve_upload(conn, tenant, upload) do
    case Approval.approve(tenant, upload, conn.assigns.actor, request_identity(conn)) do
      {:ok, %{merged: merged}} ->
        body =
          upload
          |> found_body(tenant)
          |> then(&if(merged, do: Map.put(&1, "merged", true), else: &1))

        conn |> put_status(:ok) |> json(body)

      {:error, {:not_awaiting_review, status}} ->
        conn
        |> put_status(:conflict)
        |> json(
          ResponseHelpers.with_request_id(conn, %{
            status: status,
            code: "document_not_awaiting_review",
            message: "Only a document awaiting review can be approved"
          })
        )

      {:error, :document_type_not_supported} ->
        error(
          conn,
          :unprocessable_entity,
          "document_type_not_supported",
          "Only an extracted purchase invoice or receipt can be approved"
        )

      {:error, :no_expense_account} ->
        error(
          conn,
          :unprocessable_entity,
          "no_expense_account",
          "No expense account for this vendor or the company"
        )

      {:error, :probable_duplicate} ->
        error(
          conn,
          :conflict,
          "probable_duplicate",
          "A vendor bill of the same vendor, amount and date already exists"
        )

      {:error, :forbidden} ->
        error(conn, :forbidden, "forbidden", "This endpoint requires the documents:write scope")

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp request_identity(conn) do
    %{
      request_id: conn |> get_resp_header("x-request-id") |> List.first(),
      session_digest:
        :crypto.hash(:sha256, conn.assigns.actor.api_client_id) |> Base.encode16(case: :lower)
    }
  end

  defp render_found(conn, _tenant, nil),
    do: error(conn, :not_found, "not_found", "Document not found")

  defp render_found(conn, tenant, upload),
    do: conn |> put_status(:ok) |> json(found_body(upload, tenant))

  defp found_body(upload, tenant) do
    status = Status.for_upload(tenant, upload)

    upload
    |> document_body(status)
    |> Map.merge(%{
      "record_type" => status.record_type,
      "record_id" => status.record_id,
      "proof" => status.proof
    })
  end

  defp validate(params) do
    errors =
      []
      |> require_string(params, "filename", 255)
      |> require_string(params, "external_reference", 255)
      |> check(params["content_type"] in @content_types, "content_type", "is not supported")
      |> check(params["document_type_hint"] in [nil | @hints], "document_type_hint", "is invalid")
      |> check(valid_source?(params["source"]), "source", "must be an object of at most 4 KB")

    content = decode(params["base64_content"])
    errors = check(errors, content != :error, "base64_content", "is not valid base64")

    cond do
      errors != [] ->
        {:error, {:invalid_payload, Map.new(errors)}}

      byte_size(content) > @max_bytes ->
        {:error, :document_too_large}

      true ->
        {:ok,
         %{
           filename: params["filename"],
           content_type: params["content_type"],
           content: content,
           external_reference: params["external_reference"],
           document_type_hint: params["document_type_hint"],
           source: params["source"]
         }}
    end
  end

  defp require_string(errors, params, key, max) do
    case params[key] do
      value when is_binary(value) and value != "" and byte_size(value) <= max -> errors
      _invalid -> [{key, ["must be a string of 1 to #{max} characters"]} | errors]
    end
  end

  defp valid_source?(nil), do: true
  defp valid_source?(source) when is_map(source), do: byte_size(Jason.encode!(source)) <= 4_096
  defp valid_source?(_source), do: false

  defp check(errors, true, _key, _message), do: errors
  defp check(errors, false, key, message), do: [{key, [message]} | errors]

  defp decode(value) when is_binary(value) and value != "" do
    case Base.decode64(value) do
      {:ok, content} -> content
      :error -> :error
    end
  end

  defp decode(_value), do: :error

  defp render_document(conn, http_status, upload) do
    status = Status.for_upload(conn.assigns.current_tenant, upload)

    conn
    |> put_status(http_status)
    |> json(document_body(upload, status))
  end

  defp document_body(upload, status) do
    %{
      "id" => upload.id,
      "object" => "document",
      "external_reference" => upload.meta["external_reference"],
      "status" => status.status
    }
  end

  defp error(conn, status, code, message) do
    conn
    |> put_status(status)
    |> json(
      ResponseHelpers.with_request_id(conn, %{status: "error", code: code, message: message})
    )
  end
end
