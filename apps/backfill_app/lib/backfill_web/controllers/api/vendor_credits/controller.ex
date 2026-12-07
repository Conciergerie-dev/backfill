# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.VendorCredits.Controller do
  @moduledoc """
  API controller for vendor credit management.
  """
  use BackfillWeb, :controller

  plug(
    BackfillWeb.Plugs.RequireScope,
    [scope: "finance:write"] when action in [:create, :update, :delete]
  )

  plug(BackfillWeb.Plugs.Idempotency)

  import Ash.Query

  alias Backfill.Inbound.Finance.VendorCreditWorkflow
  alias Backfill.Resources.Finance.VendorCredit
  alias BackfillWeb.Api.ControllerHelpers, as: H
  alias BackfillWeb.Api.VendorCredits.Params, as: Params
  alias BackfillWeb.Api.VendorCredits.Payloads, as: VendorCreditsControllerPayloads
  alias BackfillWeb.Api.VendorCredits.Projection, as: VendorCreditsControllerProjection
  alias BackfillWeb.Api.VendorCredits.Query, as: VendorCreditsControllerQuery

  action_fallback(BackfillWeb.Api.FallbackController)
  @object_name "vendor_credit"
  @sort_fields %{
    "created_at" => :inserted_at,
    "document_date" => :document_date,
    "status" => :application_status,
    "updated_at" => :updated_at
  }
  @conflict_errors [
    :event_idempotency_conflict,
    :expected_base_content_hash_mismatch,
    :expected_base_reference_invalid,
    :group_idempotency_conflict,
    :resource_head_integrity_invalid,
    :resource_head_missing,
    :resource_mutation_intent_conflict,
    :resource_update_target_ambiguous,
    :resource_update_target_mismatch,
    :resource_update_target_missing,
    :stale_expected_base,
    :vendor_credit_action_identity_mismatch,
    :vendor_credit_action_state_invalid,
    :vendor_credit_create_locator_conflict,
    :vendor_credit_provenance_context_conflict
  ]

  def index(conn, params) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor
    pagination_params = %{limit: limit, offset: offset} = H.pagination_params(params)

    with {:ok, sort} <- H.sort_param(params, @sort_fields, document_date: :desc),
         {:ok, query} <-
           VendorCreditsControllerQuery.build_index_query(params, %{limit: limit, offset: offset}) do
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
            VendorCreditsControllerProjection.project_vendor_credit(record)
          end,
          pagination
        )
      )
    end
  end

  def show(conn, %{"id" => id}) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor

    case VendorCredit
         |> filter(id == ^id)
         |> VendorCreditsControllerQuery.load_relationships()
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Vendor credit not found"}}

      {:ok, record} ->
        projection =
          VendorCreditsControllerProjection.project_vendor_credit(record)

        conn
        |> put_status(:ok)
        |> json(H.serialize_projected_record(record, @object_name, projection))

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch vendor credit"}}
    end
  end

  def create(conn, params) do
    tenant = conn.assigns.current_tenant
    actor = conn.assigns.actor

    result =
      with {:ok, payload} <- Params.normalize_create_attrs(params, tenant.id, "api"),
           {:ok, provenance} <- actor_provenance(conn, :create) do
        VendorCreditWorkflow.process(tenant, payload,
          actor: actor,
          actor_provenance: provenance,
          quarantine?: false
        )
      end

    case result do
      {:ok, %{document_id: id}} ->
        render_vendor_credit(conn, :created, tenant.id, actor, id)

      {:error, errors} when is_map(errors) ->
        {:error, {:invalid_payload, errors}}

      {:error, reason} ->
        mutation_error(reason)
    end
  end

  def update(conn, %{"id" => id} = params) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor

    with :ok <- Params.validate_update_params(params),
         {:credit, {:ok, %VendorCredit{} = record}} <-
           {:credit,
            VendorCredit
            |> filter(id == ^id)
            |> Ash.read_one(actor: actor, tenant: tenant_id)},
         latest_payload =
           VendorCreditsControllerPayloads.fetch_latest_payload(record.id, tenant_id, actor),
         payload = Params.normalize_update_payload(record, latest_payload, params),
         {:ok, provenance} <-
           actor_provenance(conn, :update, target_document_id: record.id),
         {:ok, %{document_id: updated_id}} <-
           VendorCreditWorkflow.process(conn.assigns.current_tenant, payload,
             actor: actor,
             actor_provenance: provenance,
             quarantine?: false
           ) do
      render_vendor_credit(conn, :ok, tenant_id, actor, updated_id)
    else
      {:credit, {:ok, nil}} -> {:error, {:not_found, "Vendor credit not found"}}
      {:credit, {:error, _reason}} -> {:error, {:server_error, "Failed to fetch vendor credit"}}
      {:error, reason} -> mutation_error(reason)
    end
  end

  def delete(conn, %{"id" => id}) do
    tenant = conn.assigns.current_tenant
    actor = conn.assigns.actor

    with {:credit, {:ok, %VendorCredit{} = credit}} <-
           {:credit,
            VendorCredit
            |> filter(id == ^id)
            |> Ash.read_one(actor: actor, tenant: tenant.id)},
         {:ok, provenance} <-
           actor_provenance(conn, :delete, target_document_id: credit.id),
         {:ok, updated} <-
           VendorCreditWorkflow.perform_action(tenant, credit, :delete,
             actor: actor,
             actor_provenance: provenance
           ) do
      conn
      |> put_status(:ok)
      |> json(H.serialize_deleted_object(updated.id, @object_name, :tombstoned))
    else
      {:credit, {:ok, nil}} -> {:error, {:not_found, "Vendor credit not found"}}
      {:credit, {:error, _reason}} -> {:error, {:server_error, "Failed to fetch vendor credit"}}
      {:error, reason} -> mutation_error(reason)
    end
  end

  defp actor_provenance(conn, action, opts \\ []) do
    request_id = conn |> get_resp_header("x-request-id") |> List.first()

    if is_binary(request_id) do
      case H.command_idempotency_key(request_id, get_req_header(conn, "idempotency-key")) do
        {:ok, command_key} ->
          provenance = [
            surface: :api,
            action: action,
            idempotency_scope: "vendor_credit:api:command",
            idempotency_key: command_key,
            correlation_id: request_id,
            executor_id: "BackfillWeb.Api.VendorCredits.Controller:#{action}"
          ]

          {:ok, Keyword.merge(provenance, Keyword.take(opts, [:target_document_id]))}

        {:error, message} ->
          {:error, {:invalid_idempotency_key, message}}
      end
    else
      {:error, {:server_error, "Authenticated API request identity is required"}}
    end
  end

  defp mutation_error({:invalid_payload, errors, _meta}),
    do: {:error, {:invalid_payload, errors}}

  defp mutation_error({:invalid_payload, _errors} = error), do: {:error, error}
  defp mutation_error({:invalid_idempotency_key, _message} = error), do: {:error, error}

  defp mutation_error(reason) when reason in @conflict_errors,
    do:
      {:error,
       {:conflict, "Vendor credit command conflicts with its accepted identity or current head"}}

  defp mutation_error(%Ash.Error.Invalid{} = detail),
    do: {:error, {:invalid_payload, H.format_ash_error(detail)}}

  defp mutation_error({:processing_failed, %{detail: detail}}), do: mutation_error(detail)
  defp mutation_error({:processing_failed, %{reason: reason}}), do: mutation_error(reason)

  defp mutation_error(_reason),
    do: {:error, {:server_error, "Failed to record vendor credit mutation atomically"}}

  defp render_vendor_credit(conn, status, tenant_id, actor, id) do
    case VendorCredit
         |> filter(id == ^id)
         |> VendorCreditsControllerQuery.load_relationships()
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Vendor credit not found"}}

      {:ok, record} ->
        conn
        |> put_status(status)
        |> json(
          H.serialize_projected_record(
            record,
            @object_name,
            VendorCreditsControllerProjection.project_vendor_credit(record)
          )
        )

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch vendor credit"}}
    end
  end
end
