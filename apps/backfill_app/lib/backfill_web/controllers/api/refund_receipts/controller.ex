# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.RefundReceipts.Controller do
  @moduledoc """
  API controller for refund receipt management.
  """
  use BackfillWeb, :controller

  plug(
    BackfillWeb.Plugs.RequireScope,
    [scope: "finance:write"] when action in [:create, :update, :delete]
  )

  plug(BackfillWeb.Plugs.Idempotency)

  import Ash.Query

  alias Backfill.Inbound.Finance.RefundReceiptWorkflow
  alias Backfill.Provenance.RefundReceiptCommandIdentity
  alias Backfill.Resources.Finance.RefundReceipt
  alias BackfillWeb.Api.ControllerHelpers, as: H
  alias BackfillWeb.Api.RefundReceipts.Params, as: Params
  alias BackfillWeb.Api.RefundReceipts.Payloads, as: RefundReceiptsControllerPayloads
  alias BackfillWeb.Api.RefundReceipts.Projection, as: RefundReceiptsControllerProjection
  alias BackfillWeb.Api.RefundReceipts.Query, as: RefundReceiptsControllerQuery

  action_fallback(BackfillWeb.Api.FallbackController)
  @object_name "refund_receipt"
  @sort_fields %{
    "created_at" => :inserted_at,
    "document_date" => :document_date,
    "status" => :status,
    "updated_at" => :updated_at
  }
  @input_errors [
    :refund_receipt_account_dependency_invalid,
    :refund_receipt_account_id_invalid,
    :refund_receipt_actor_provenance_required,
    :refund_receipt_create_target_not_allowed,
    :refund_receipt_customer_dependency_ambiguous,
    :refund_receipt_customer_dependency_missing,
    :refund_receipt_dependency_payload_missing,
    :refund_receipt_source_sales_receipt_missing,
    :refund_receipt_update_target_required
  ]
  @input_provenance_errors ~w(
    refund_receipt_account_id_invalid
    refund_receipt_account_id_required
    refund_receipt_command_schema_unsupported
    refund_receipt_deposit_account_id_invalid
    refund_receipt_deposit_account_id_required
    refund_receipt_header_schema_unsupported
    refund_receipt_line_account_id_invalid
    refund_receipt_line_account_id_required
    refund_receipt_line_key_duplicate
    refund_receipt_line_key_missing
    refund_receipt_line_key_unstable
    refund_receipt_line_schema_unsupported
    refund_receipt_lines_schema_unsupported
  )
  @conflict_provenance_errors ~w(
    refund_receipt_base_account_id_required
    refund_receipt_base_line_key_duplicate
    refund_receipt_base_line_key_missing
    refund_receipt_base_line_key_unstable
    refund_receipt_base_schema_unsupported
    refund_receipt_dependency_evidence_invalid
    refund_receipt_dependency_verification_required
    refund_receipt_source_link_evidence_invalid
  )
  @conflict_errors [
    :event_idempotency_conflict,
    :group_idempotency_conflict,
    :refund_receipt_action_state_invalid,
    :refund_receipt_create_locator_conflict,
    :refund_receipt_source_link_change_forbidden,
    :refund_receipt_source_link_not_supported,
    :refund_receipt_status_transition_required,
    :resource_head_integrity_invalid,
    :resource_head_missing,
    :resource_mutation_intent_conflict,
    :resource_update_locator_missing,
    :resource_update_target_ambiguous,
    :resource_update_target_mismatch,
    :resource_update_target_missing,
    :stale_expected_base
  ]
  @input_error_messages Enum.flat_map(@input_errors, &[Atom.to_string(&1), inspect(&1)])
  @conflict_error_messages Enum.flat_map(@conflict_errors, &[Atom.to_string(&1), inspect(&1)])
  @input_provenance_error_messages Enum.flat_map(
                                     @input_provenance_errors,
                                     &[&1, ":#{&1}", inspect({:invalid_provenance, &1})]
                                   )
  @conflict_provenance_error_messages Enum.flat_map(
                                        @conflict_provenance_errors,
                                        &[&1, ":#{&1}", inspect({:invalid_provenance, &1})]
                                      )
  @input_messages @input_error_messages ++ @input_provenance_error_messages
  @conflict_messages @conflict_error_messages ++ @conflict_provenance_error_messages

  def index(conn, params) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor
    pagination_params = %{limit: limit, offset: offset} = H.pagination_params(params)

    with {:ok, sort} <- H.sort_param(params, @sort_fields, document_date: :desc),
         {:ok, query} <-
           RefundReceiptsControllerQuery.build_index_query(params, %{limit: limit, offset: offset}) do
      query = H.apply_sort(query, sort)

      {records, pagination} =
        H.read_page!(query, pagination_params, actor: actor, tenant: tenant_id)

      payloads =
        RefundReceiptsControllerPayloads.fetch_latest_payloads(records, tenant_id, actor)

      conn
      |> put_status(:ok)
      |> json(
        H.serialize_projected_list(
          records,
          @object_name,
          fn record ->
            RefundReceiptsControllerProjection.project_refund_receipt(
              record,
              Map.get(payloads, record.id, %{})
            )
          end,
          pagination
        )
      )
    end
  end

  def show(conn, %{"id" => id}) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor

    case RefundReceipt
         |> filter(id == ^id)
         |> RefundReceiptsControllerQuery.load_relationships()
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Refund receipt not found"}}

      {:ok, record} ->
        payload =
          RefundReceiptsControllerPayloads.fetch_latest_payload(record.id, tenant_id, actor)

        projection =
          RefundReceiptsControllerProjection.project_refund_receipt(record, payload)

        conn
        |> put_status(:ok)
        |> json(H.serialize_projected_record(record, @object_name, projection))

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch refund receipt"}}
    end
  end

  def create(conn, params) do
    tenant = conn.assigns.current_tenant
    actor = conn.assigns.actor

    with {:ok, provenance} <- actor_provenance(conn, :create),
         command_key = Keyword.fetch!(provenance, :idempotency_key),
         {:ok, payload} <-
           Params.normalize_create_attrs(params, tenant.id, "api",
             default_refund_id:
               RefundReceiptCommandIdentity.generated_source_id(:api, command_key)
           ) do
      case RefundReceiptWorkflow.process(tenant, payload,
             actor: actor,
             actor_provenance: provenance
           ) do
        {:ok, %{document_id: id}} ->
          render_refund_receipt(conn, :created, tenant.id, actor, id)

        {:error, reason} ->
          refund_receipt_mutation_error(reason)
      end
    else
      {:error, errors} when is_map(errors) -> {:error, {:invalid_payload, errors}}
      {:error, reason} -> refund_receipt_mutation_error(reason)
    end
  end

  def update(conn, %{"id" => id} = params) do
    tenant = conn.assigns.current_tenant
    tenant_id = tenant.id
    actor = conn.assigns.actor

    case RefundReceipt
         |> filter(id == ^id)
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Refund receipt not found"}}

      {:ok, record} ->
        latest_payload =
          RefundReceiptsControllerPayloads.fetch_latest_payload(record.id, tenant_id, actor)

        payload = Params.normalize_update_payload(record, latest_payload, params)

        with {:ok, provenance} <-
               actor_provenance(conn, :update, target_document_id: record.id),
             {:ok, %{document_id: document_id}} <-
               RefundReceiptWorkflow.process(tenant, payload,
                 actor: actor,
                 actor_provenance: provenance
               ) do
          render_refund_receipt(conn, :ok, tenant_id, actor, document_id)
        else
          {:error, reason} -> refund_receipt_mutation_error(reason)
        end

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch refund receipt"}}
    end
  end

  def delete(conn, %{"id" => id}) do
    tenant = conn.assigns.current_tenant
    tenant_id = tenant.id
    actor = conn.assigns.actor

    case RefundReceipt
         |> filter(id == ^id)
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Refund receipt not found"}}

      {:ok, record} ->
        with {:ok, provenance} <-
               actor_provenance(conn, :delete, target_document_id: record.id),
             {:ok, _updated} <-
               RefundReceiptWorkflow.perform_action(tenant, record, :delete,
                 actor: actor,
                 actor_provenance: provenance
               ) do
          conn
          |> put_status(:ok)
          |> json(%{"id" => id, "object" => @object_name, "deleted" => true})
        else
          {:error, reason} ->
            refund_receipt_mutation_error(reason)
        end

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch refund receipt"}}
    end
  end

  defp render_refund_receipt(conn, status, tenant_id, actor, id) do
    case RefundReceipt
         |> filter(id == ^id)
         |> RefundReceiptsControllerQuery.load_relationships()
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Refund receipt not found"}}

      {:ok, record} ->
        payload =
          RefundReceiptsControllerPayloads.fetch_latest_payload(record.id, tenant_id, actor)

        conn
        |> put_status(status)
        |> json(
          H.serialize_projected_record(
            record,
            @object_name,
            RefundReceiptsControllerProjection.project_refund_receipt(record, payload)
          )
        )

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch refund receipt"}}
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
            idempotency_scope: "refund_receipt:api:command",
            idempotency_key: command_key,
            correlation_id: request_id,
            executor_id: "BackfillWeb.Api.RefundReceipts.Controller:#{action}"
          ]

          {:ok, Keyword.merge(provenance, Keyword.take(opts, [:target_document_id]))}

        {:error, message} ->
          {:error, {:invalid_idempotency_key, message}}
      end
    else
      {:error, {:server_error, "Authenticated API request identity is required"}}
    end
  end

  defp refund_receipt_mutation_error({:invalid_idempotency_key, _message} = reason),
    do: {:error, reason}

  defp refund_receipt_mutation_error({:invalid_payload, errors, _meta}),
    do: {:error, {:invalid_payload, errors}}

  defp refund_receipt_mutation_error({:invalid_payload, _errors} = reason),
    do: {:error, reason}

  defp refund_receipt_mutation_error(%Ash.Error.Invalid{} = detail),
    do: {:error, {:invalid_payload, H.format_ash_error(detail)}}

  defp refund_receipt_mutation_error({:processing_failed, %{detail: detail}}),
    do: refund_receipt_mutation_error(detail)

  defp refund_receipt_mutation_error({:processing_failed, %{reason: reason}}),
    do: refund_receipt_mutation_error(reason)

  defp refund_receipt_mutation_error(%{message: reason}) do
    cond do
      reason in @input_messages -> refund_receipt_input_error()
      reason in @conflict_messages -> refund_receipt_conflict_error()
      true -> refund_receipt_server_error()
    end
  end

  defp refund_receipt_mutation_error({:invalid_provenance, reason})
       when reason in @input_provenance_errors,
       do: refund_receipt_input_error()

  defp refund_receipt_mutation_error({:invalid_provenance, reason})
       when reason in @conflict_provenance_errors,
       do: refund_receipt_conflict_error()

  defp refund_receipt_mutation_error(reason) when reason in @input_errors,
    do: refund_receipt_input_error()

  defp refund_receipt_mutation_error(reason) when reason in @conflict_errors do
    refund_receipt_conflict_error()
  end

  defp refund_receipt_mutation_error(_reason), do: refund_receipt_server_error()

  defp refund_receipt_conflict_error,
    do:
      {:error,
       {:conflict, "RefundReceipt command conflicts with its accepted identity or current head"}}

  defp refund_receipt_input_error,
    do:
      {:error,
       {:invalid_payload,
        %{
          base:
            "RefundReceipt references and line details must resolve exactly within the authenticated tenant"
        }}}

  defp refund_receipt_server_error,
    do: {:error, {:server_error, "Failed to record RefundReceipt command atomically"}}
end
