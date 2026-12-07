# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.PurchaseOrders.Controller do
  @moduledoc """
  API controller for purchase order management.
  """
  use BackfillWeb, :controller

  plug(
    BackfillWeb.Plugs.RequireScope,
    [scope: "finance:write"] when action in [:create, :update, :delete]
  )

  plug(BackfillWeb.Plugs.Idempotency)

  import Ash.Query

  alias Backfill.Domains.Procurement
  alias Backfill.Inbound.Finance.PurchaseOrderWorkflow
  alias Backfill.Resources.Finance.PurchaseOrder
  alias BackfillWeb.Api.ControllerHelpers, as: H
  alias BackfillWeb.Api.PurchaseOrders.Projection, as: PurchaseOrdersControllerProjection
  alias BackfillWeb.Api.PurchaseOrders.Query, as: PurchaseOrdersControllerQuery
  alias BackfillWeb.Api.PurchaseOrders.Params, as: Params

  action_fallback(BackfillWeb.Api.FallbackController)
  @object_name "purchase_order"
  @sort_fields %{
    "created_at" => :inserted_at,
    "issued_at" => :issued_at,
    "status" => :approval_status,
    "updated_at" => :updated_at
  }

  def index(conn, params) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor
    pagination_params = %{limit: limit, offset: offset} = H.pagination_params(params)

    with {:ok, sort} <- H.sort_param(params, @sort_fields, issued_at: :desc),
         {:ok, query} <-
           PurchaseOrdersControllerQuery.build_index_query(params, %{limit: limit, offset: offset}) do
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
            PurchaseOrdersControllerProjection.project_purchase_order(record)
          end,
          pagination
        )
      )
    end
  end

  def show(conn, %{"id" => id}) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor

    case PurchaseOrder
         |> filter(id == ^id)
         |> PurchaseOrdersControllerQuery.load_relationships()
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Purchase order not found"}}

      {:ok, record} ->
        projection =
          PurchaseOrdersControllerProjection.project_purchase_order(record)

        conn
        |> put_status(:ok)
        |> json(H.serialize_projected_record(record, @object_name, projection))

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch purchase order"}}
    end
  end

  def create(conn, params) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor

    with {:ok, attrs} <- Params.normalize_create_attrs(params, tenant_id, "api") do
      case Procurement.create_canonical_purchase_order(attrs, tenant: tenant_id, actor: actor) do
        {:ok, record} ->
          render_purchase_order(conn, :created, tenant_id, actor, record.id)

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

    case PurchaseOrder
         |> filter(id == ^id)
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Purchase order not found"}}

      {:ok, record} ->
        update_attrs = Params.normalize_update_attrs(params)

        case PurchaseOrderWorkflow.update(record, update_attrs, actor: actor, tenant: tenant_id) do
          {:ok, updated} -> render_purchase_order(conn, :ok, tenant_id, actor, updated.id)
          {:error, error} -> {:error, {:invalid_payload, H.format_ash_error(error)}}
        end

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch purchase order"}}
    end
  end

  def delete(conn, %{"id" => id}) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor

    case PurchaseOrder
         |> filter(id == ^id)
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Purchase order not found"}}

      {:ok, record} ->
        case PurchaseOrderWorkflow.delete(record, actor: actor, tenant: tenant_id) do
          {:ok, _action} ->
            conn
            |> put_status(:ok)
            |> json(%{"id" => id, "object" => @object_name, "deleted" => true})

          {:error, error} ->
            H.lifecycle_error(error)
        end

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch purchase order"}}
    end
  end

  defp render_purchase_order(conn, status, tenant_id, actor, id) do
    case PurchaseOrder
         |> filter(id == ^id)
         |> PurchaseOrdersControllerQuery.load_relationships()
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Purchase order not found"}}

      {:ok, record} ->
        conn
        |> put_status(status)
        |> json(
          H.serialize_projected_record(
            record,
            @object_name,
            PurchaseOrdersControllerProjection.project_purchase_order(record)
          )
        )

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch purchase order"}}
    end
  end
end
