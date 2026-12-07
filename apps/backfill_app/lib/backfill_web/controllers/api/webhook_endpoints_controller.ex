# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.WebhookEndpointsController do
  @moduledoc """
  API controller for outbound webhook endpoint subscriptions.
  """
  use BackfillWeb, :controller

  plug(BackfillWeb.Plugs.RequireScope, [scope: "connectors:read"] when action in [:index])

  plug(
    BackfillWeb.Plugs.RequireScope,
    [scope: "connectors:write"] when action in [:create, :delete]
  )

  plug(BackfillWeb.Plugs.Idempotency)

  alias Backfill.Audit
  alias Backfill.Webhooks
  alias BackfillWeb.Api.ControllerHelpers, as: H

  action_fallback(BackfillWeb.Api.FallbackController)

  def index(conn, params) do
    tenant_id = conn.assigns.current_tenant.id
    pagination_params = H.pagination_params(params)
    {endpoints, total_count} = Webhooks.list_endpoints(tenant_id, pagination_params)
    pagination = H.pagination(pagination_params, total_count, length(endpoints))

    conn
    |> put_status(:ok)
    |> json(%{
      "object" => "list",
      "data" => Enum.map(endpoints, &serialize_endpoint/1),
      "pagination" => pagination
    })
  end

  def create(conn, params) do
    tenant_id = conn.assigns.current_tenant.id

    case Webhooks.create_endpoint(tenant_id, params) do
      {:ok, endpoint, secret} ->
        audit_endpoint_created(conn, tenant_id, endpoint)

        conn
        |> put_status(:created)
        |> json(%{
          "id" => endpoint.id,
          "object" => "webhook_endpoint",
          "data" => endpoint |> serialize_endpoint_data() |> Map.put("secret", secret)
        })

      {:error, changeset} ->
        {:error, {:invalid_payload, changeset_errors(changeset)}}
    end
  end

  def delete(conn, %{"id" => id}) do
    tenant_id = conn.assigns.current_tenant.id

    case Webhooks.delete_endpoint(tenant_id, id) do
      {:ok, endpoint} ->
        audit_endpoint_deleted(conn, tenant_id, endpoint)

        conn
        |> put_status(:ok)
        |> json(H.serialize_deleted_object(id, "webhook_endpoint"))

      {:error, :not_found} ->
        {:error, {:not_found, "Webhook endpoint not found"}}

      {:error, changeset} ->
        {:error, {:invalid_payload, changeset_errors(changeset)}}
    end
  end

  defp serialize_endpoint(endpoint) do
    %{
      "id" => endpoint.id,
      "object" => "webhook_endpoint",
      "data" => serialize_endpoint_data(endpoint)
    }
  end

  defp serialize_endpoint_data(endpoint) do
    %{
      "url" => endpoint.url,
      "description" => endpoint.description,
      "event_types" => endpoint.event_types,
      "secret_prefix" => endpoint.secret_prefix,
      "status" => endpoint.status,
      "last_success_at" => iso8601(endpoint.last_success_at),
      "last_failure_at" => iso8601(endpoint.last_failure_at),
      "created_at" => iso8601(endpoint.inserted_at),
      "updated_at" => iso8601(endpoint.updated_at)
    }
  end

  defp changeset_errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Enum.reduce(opts, message, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
  end

  defp audit_endpoint_created(conn, tenant_id, endpoint) do
    Audit.log(tenant_id, %{
      actor_type: "api_client",
      actor_id: api_client_id(conn),
      actor_label: api_client_label(conn),
      action: "webhook_endpoint.created",
      resource_type: "webhook_endpoint",
      resource_id: endpoint.id,
      summary: "Created webhook endpoint #{endpoint.url}",
      metadata: endpoint_metadata(endpoint),
      ip_address: request_ip(conn)
    })
  end

  defp audit_endpoint_deleted(conn, tenant_id, endpoint) do
    Audit.log(tenant_id, %{
      actor_type: "api_client",
      actor_id: api_client_id(conn),
      actor_label: api_client_label(conn),
      action: "webhook_endpoint.deleted",
      resource_type: "webhook_endpoint",
      resource_id: endpoint.id,
      summary: "Deleted webhook endpoint #{endpoint.url}",
      metadata: endpoint_metadata(endpoint),
      ip_address: request_ip(conn)
    })
  end

  defp endpoint_metadata(endpoint) do
    %{
      url: endpoint.url,
      description: endpoint.description,
      event_types: endpoint.event_types,
      secret_prefix: endpoint.secret_prefix,
      status: endpoint.status
    }
  end

  defp api_client_id(%{assigns: %{api_client: %{id: id}}}), do: id
  defp api_client_id(%{assigns: %{actor: %{api_client_id: id}}}), do: id
  defp api_client_id(_conn), do: nil

  defp api_client_label(%{assigns: %{api_client: %{name: name}}}) when is_binary(name), do: name
  defp api_client_label(%{assigns: %{actor: %{api_client_name: name}}}), do: name
  defp api_client_label(_conn), do: nil

  defp request_ip(%{remote_ip: ip}) when is_tuple(ip), do: ip |> :inet.ntoa() |> to_string()
  defp request_ip(_conn), do: nil

  defp iso8601(nil), do: nil
  defp iso8601(value), do: DateTime.to_iso8601(value)
end
