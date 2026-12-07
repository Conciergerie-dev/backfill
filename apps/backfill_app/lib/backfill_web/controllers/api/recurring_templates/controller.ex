# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.RecurringTemplates.Controller do
  @moduledoc """
  API controller for recurring invoice and vendor bill schedules.
  """
  use BackfillWeb, :controller

  plug(BackfillWeb.Plugs.RequireScope, [scope: "finance:write"] when action in [:create])

  plug(BackfillWeb.Plugs.Idempotency)

  alias Backfill.Domains.Finance
  alias BackfillWeb.Api.ControllerHelpers, as: H
  alias BackfillWeb.RecurringTemplates.Params, as: RecurringTemplateParams

  action_fallback(BackfillWeb.Api.FallbackController)

  @object_name "recurring_template"

  def index(conn, params) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor
    pagination_params = %{limit: limit, offset: offset} = H.pagination_params(params)

    with {:ok, templates} <- Finance.list_recurring_templates(tenant: tenant_id, actor: actor) do
      records =
        templates
        |> Enum.filter(&matches_filters?(&1, params))
        |> Enum.sort_by(&next_run_sort_key/1)

      page_records =
        records
        |> Enum.drop(offset)
        |> Enum.take(limit)

      conn
      |> put_status(:ok)
      |> json(
        H.serialize_runtime_list(
          page_records,
          @object_name,
          &RecurringTemplateParams.serialize/1,
          H.pagination(pagination_params, length(records), length(page_records))
        )
      )
    end
  end

  def create(conn, params) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor

    with {:ok, attrs} <- RecurringTemplateParams.build_attrs(params),
         {:ok, template} <-
           Finance.create_recurring_template(attrs, tenant: tenant_id, actor: actor) do
      conn
      |> put_status(:created)
      |> json(
        H.serialize_runtime_record(
          template,
          @object_name,
          RecurringTemplateParams.serialize(template)
        )
      )
    else
      {:error, message} when is_binary(message) ->
        {:error, {:invalid_payload, %{"recurring_template" => message}}}

      {:error, error} ->
        {:error, {:invalid_payload, H.format_ash_error(error)}}
    end
  end

  defp matches_filters?(template, params) do
    matches_entity_type?(template, params["entity_type"]) and
      matches_active?(template, params["active"])
  end

  defp matches_entity_type?(_template, nil), do: true

  defp matches_entity_type?(template, entity_type),
    do: Atom.to_string(template.entity_type) == entity_type

  defp matches_active?(_template, nil), do: true
  defp matches_active?(template, "true"), do: template.active
  defp matches_active?(template, "false"), do: not template.active
  defp matches_active?(template, active) when is_boolean(active), do: template.active == active
  defp matches_active?(_template, _active), do: true

  defp next_run_sort_key(%{next_run_at: nil}), do: {1, ~U[9999-12-31 00:00:00Z]}
  defp next_run_sort_key(%{next_run_at: next_run_at}), do: {0, next_run_at}
end
