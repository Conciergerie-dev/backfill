# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Items.Controller do
  @moduledoc """
  API controller for item/product management.
  """
  use BackfillWeb, :controller

  plug(
    BackfillWeb.Plugs.RequireScope,
    [scope: "finance:write"] when action in [:create, :update, :delete]
  )

  plug(BackfillWeb.Plugs.Idempotency)

  import Ash.Query

  alias Backfill.Contracts.Surface.Item, as: Contract
  alias Backfill.Domains.Finance
  alias Backfill.Resources.Finance.Item
  alias BackfillWeb.Api.ControllerHelpers, as: H
  alias BackfillWeb.Api.Items.Params, as: ItemsControllerParams
  alias BackfillWeb.Api.Items.Projection, as: ItemsControllerProjection
  alias BackfillWeb.Api.Items.Query, as: ItemsControllerQuery

  action_fallback(BackfillWeb.Api.FallbackController)
  @object_name "item"
  @sort_fields %{
    "created_at" => :inserted_at,
    "name" => :name,
    "type" => :item_type,
    "updated_at" => :updated_at
  }

  def index(conn, params) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor
    pagination_params = %{limit: limit, offset: offset} = H.pagination_params(params)

    with {:ok, sort} <- H.sort_param(params, @sort_fields, inserted_at: :desc),
         {:ok, query} <-
           ItemsControllerQuery.build_index_query(params, %{limit: limit, offset: offset}) do
      query = H.apply_sort(query, sort)

      {records, pagination} =
        H.read_page!(query, pagination_params, actor: actor, tenant: tenant_id)

      conn
      |> put_status(:ok)
      |> json(
        H.serialize_projected_list(
          records,
          @object_name,
          &ItemsControllerProjection.project_item/1,
          pagination
        )
      )
    end
  end

  def show(conn, %{"id" => id}) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor

    case Item
         |> filter(id == ^id)
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Item not found"}}

      {:ok, record} ->
        conn
        |> put_status(:ok)
        |> json(
          H.serialize_projected_record(
            record,
            @object_name,
            ItemsControllerProjection.project_item(record)
          )
        )

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch item"}}
    end
  end

  def create(conn, params) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor

    with {:ok, ingest_params} <- H.build_ingest_params(params, Contract, tenant_id) do
      case Finance.create_canonical_item(ingest_params,
             tenant: tenant_id,
             actor: actor
           ) do
        {:ok, record} ->
          conn
          |> put_status(:created)
          |> json(
            H.serialize_projected_record(
              record,
              @object_name,
              ItemsControllerProjection.project_item(record)
            )
          )

        {:error, error} ->
          {:error, {:invalid_payload, H.format_ash_error(error)}}
      end
    end
  end

  def update(conn, %{"id" => id} = params) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor

    case Item
         |> filter(id == ^id)
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Item not found"}}

      {:ok, record} ->
        case ItemsControllerParams.normalize_update_params(params) do
          {:ok, update_attrs} ->
            case Ash.update(record, update_attrs,
                   action: :update,
                   actor: actor,
                   tenant: tenant_id
                 ) do
              {:ok, updated} ->
                conn
                |> put_status(:ok)
                |> json(
                  H.serialize_projected_record(
                    updated,
                    @object_name,
                    ItemsControllerProjection.project_item(updated)
                  )
                )

              {:error, error} ->
                {:error, {:invalid_payload, H.format_ash_error(error)}}
            end

          {:error, errors} ->
            {:error, {:invalid_payload, errors}}
        end

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch item"}}
    end
  end

  def delete(conn, %{"id" => id}) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor

    case Item
         |> filter(id == ^id)
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Item not found"}}

      {:ok, record} ->
        case Ash.destroy(record, actor: actor, tenant: tenant_id) do
          :ok ->
            conn
            |> put_status(:ok)
            |> json(H.serialize_deleted(id, Contract))

          {:error, _} ->
            {:error, {:server_error, "Failed to delete item"}}
        end

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch item"}}
    end
  end
end
