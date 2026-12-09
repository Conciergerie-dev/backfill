# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Documents.Controller do
  @moduledoc """
  API controller for documents deposited for extraction (fork of Backfill).

  A document lands in the inbox as an upload; the extraction worker turns it into a
  review task. Deposits are idempotent on the client's `external_reference`.
  """
  use BackfillWeb, :controller

  plug(BackfillWeb.Plugs.RequireScope, scope: "documents:write")

  alias Backfill.Documents.Deposit
  alias BackfillWeb.Api.ResponseHelpers

  @content_types ~w(application/pdf image/jpeg image/png image/webp)
  @hints ~w(invoice receipt quote)
  # Base64 of this many bytes stays under the 8 MB request parser limit.
  @max_bytes 6_000_000

  action_fallback(BackfillWeb.Api.FallbackController)

  @doc "POST /v1/documents"
  def create(conn, params) do
    with {:ok, attrs} <- validate(params) do
      tenant = conn.assigns.current_tenant

      case Deposit.deposit(tenant, attrs, conn.assigns.actor) do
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

        {:error, :forbidden} ->
          error(conn, :forbidden, "forbidden", "This endpoint requires the documents:write scope")

        {:error, reason} ->
          {:error, reason}
      end
    else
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

  defp validate(params) do
    errors =
      []
      |> require_string(params, "filename", 255)
      |> require_string(params, "external_reference", 255)
      |> check(params["content_type"] in @content_types, "content_type", "is not supported")
      |> check(params["document_type_hint"] in [nil | @hints], "document_type_hint", "is invalid")
      |> check(
        params["source"] in [nil] or is_map(params["source"]),
        "source",
        "must be an object"
      )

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

  defp check(errors, true, _key, _message), do: errors
  defp check(errors, false, key, message), do: [{key, [message]} | errors]

  defp decode(value) when is_binary(value) and value != "" do
    case Base.decode64(value) do
      {:ok, content} -> content
      :error -> :error
    end
  end

  defp decode(_value), do: :error

  defp render_document(conn, status, upload) do
    conn
    |> put_status(status)
    |> json(%{
      "id" => upload.id,
      "object" => "document",
      "external_reference" => upload.meta["external_reference"],
      "status" => "processing"
    })
  end

  defp error(conn, status, code, message) do
    conn
    |> put_status(status)
    |> json(
      ResponseHelpers.with_request_id(conn, %{status: "error", code: code, message: message})
    )
  end
end
