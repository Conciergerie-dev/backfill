# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Quotes.Controller do
  @moduledoc """
  API controller for quote management.
  """
  use BackfillWeb, :controller

  plug(
    BackfillWeb.Plugs.RequireScope,
    [scope: "finance:write"] when action in [:create, :update, :delete]
  )

  plug(BackfillWeb.Plugs.Idempotency)

  import Ash.Query

  alias Backfill.Inbound.Finance.QuoteWorkflow
  alias Backfill.Resources.Finance.Quote
  alias BackfillWeb.Api.ControllerHelpers, as: H
  alias BackfillWeb.Api.Quotes.Projection, as: QuotesControllerProjection
  alias BackfillWeb.Api.Quotes.Query, as: QuotesControllerQuery
  alias BackfillWeb.Api.Quotes.Params, as: Params

  action_fallback(BackfillWeb.Api.FallbackController)
  @object_name "quote"
  @sort_fields %{
    "created_at" => :inserted_at,
    "expires_at" => :expires_at,
    "issued_at" => :issued_at,
    "status" => :status,
    "updated_at" => :updated_at
  }

  def index(conn, params) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor
    pagination_params = %{limit: limit, offset: offset} = H.pagination_params(params)

    with {:ok, sort} <- H.sort_param(params, @sort_fields, issued_at: :desc),
         {:ok, query} <-
           QuotesControllerQuery.build_index_query(params, %{limit: limit, offset: offset}) do
      query = H.apply_sort(query, sort)

      {records, pagination} =
        H.read_page!(query, pagination_params, actor: actor, tenant: tenant_id)

      conn
      |> put_status(:ok)
      |> json(
        H.serialize_projected_list(
          records,
          @object_name,
          fn record ->
            QuotesControllerProjection.project_quote(record)
          end,
          pagination
        )
      )
    end
  end

  def show(conn, %{"id" => id}) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor

    case Quote
         |> filter(id == ^id)
         |> QuotesControllerQuery.load_relationships()
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Quote not found"}}

      {:ok, record} ->
        projection =
          QuotesControllerProjection.project_quote(record)

        conn
        |> put_status(:ok)
        |> json(H.serialize_projected_record(record, @object_name, projection))

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch quote"}}
    end
  end

  def create(conn, params) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor

    with {:ok, attrs} <- Params.normalize_create_attrs(params, tenant_id, "api") do
      case QuoteWorkflow.create(conn.assigns.current_tenant, attrs, actor: actor) do
        {:ok, record} ->
          render_quote(conn, :created, tenant_id, actor, record.id)

        {:error, error} ->
          {:error, {:invalid_payload, H.format_ash_error(error)}}
      end
    else
      {:error, errors} ->
        {:error, {:invalid_payload, errors}}
    end
  end

  def update(conn, %{"id" => id} = params) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor

    case Quote
         |> filter(id == ^id)
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Quote not found"}}

      {:ok, record} ->
        update_attrs = Params.normalize_update_attrs(params)

        case QuoteWorkflow.update(record, update_attrs, actor: actor, tenant: tenant_id) do
          {:ok, updated} -> render_quote(conn, :ok, tenant_id, actor, updated.id)
          {:error, error} -> {:error, {:invalid_payload, H.format_ash_error(error)}}
        end

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch quote"}}
    end
  end

  def delete(conn, %{"id" => id}) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor

    case Quote
         |> filter(id == ^id)
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Quote not found"}}

      {:ok, record} ->
        case QuoteWorkflow.delete(record, actor: actor, tenant: tenant_id) do
          {:ok, _action} ->
            conn
            |> put_status(:ok)
            |> json(%{"id" => id, "object" => @object_name, "deleted" => true})

          {:error, error} ->
            H.lifecycle_error(error)
        end

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch quote"}}
    end
  end

  defp render_quote(conn, status, tenant_id, actor, id) do
    case Quote
         |> filter(id == ^id)
         |> QuotesControllerQuery.load_relationships()
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Quote not found"}}

      {:ok, record} ->
        conn
        |> put_status(status)
        |> json(
          H.serialize_projected_record(
            record,
            @object_name,
            QuotesControllerProjection.project_quote(record)
          )
        )

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch quote"}}
    end
  end
end
