# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.SalesReceipts.Controller do
  @moduledoc """
  API controller for sales receipt management.
  """
  use BackfillWeb, :controller

  plug(
    BackfillWeb.Plugs.RequireScope,
    [scope: "finance:write"]
    when action in [:create, :update, :delete, :submit, :approve, :reject, :void]
  )

  plug(BackfillWeb.Plugs.Idempotency)

  import Ash.Query

  alias Backfill.Inbound.Finance.SalesReceiptWorkflow
  alias Backfill.Platform.TransactionCalculator
  alias Backfill.Resources.Finance.SalesReceipt
  alias BackfillWeb.Api.ControllerHelpers, as: H
  alias BackfillWeb.Api.SalesReceipts.Payloads, as: SalesReceiptsControllerPayloads
  alias BackfillWeb.Api.SalesReceipts.Projection, as: SalesReceiptsControllerProjection
  alias BackfillWeb.Api.SalesReceipts.Query, as: SalesReceiptsControllerQuery
  alias BackfillWeb.Api.SalesReceipts.Params, as: Params

  action_fallback(BackfillWeb.Api.FallbackController)
  @object_name "sales_receipt"
  @sort_fields %{
    "created_at" => :inserted_at,
    "document_date" => :receipt_date,
    "status" => :approval_status,
    "updated_at" => :updated_at
  }
  @input_errors [
    :sales_receipt_account_dependency_invalid,
    :sales_receipt_account_id_invalid,
    :sales_receipt_actor_provenance_required,
    :sales_receipt_create_target_not_allowed,
    :sales_receipt_customer_dependency_ambiguous,
    :sales_receipt_customer_dependency_missing,
    :sales_receipt_dependency_payload_missing,
    :sales_receipt_update_target_required
  ]
  @input_provenance_errors ~w(
    sales_receipt_account_id_invalid
    sales_receipt_account_id_required
    sales_receipt_command_schema_unsupported
    sales_receipt_header_schema_unsupported
    sales_receipt_line_key_duplicate
    sales_receipt_line_key_missing
    sales_receipt_line_key_unstable
    sales_receipt_line_schema_unsupported
    sales_receipt_lines_schema_unsupported
  )
  @conflict_errors [
    :event_idempotency_conflict,
    :expected_base_content_hash_mismatch,
    :expected_base_reference_invalid,
    :group_idempotency_conflict,
    :resource_head_integrity_invalid,
    :resource_head_missing,
    :resource_mutation_intent_conflict,
    :resource_update_locator_missing,
    :resource_update_target_ambiguous,
    :resource_update_target_mismatch,
    :resource_update_target_missing,
    :sales_receipt_account_dependency_changed,
    :sales_receipt_action_identity_mismatch,
    :sales_receipt_action_state_invalid,
    :sales_receipt_bank_linked_shared_host_required,
    :sales_receipt_create_locator_conflict,
    :sales_receipt_customer_dependency_changed,
    :sales_receipt_provenance_context_conflict,
    :stale_expected_base
  ]
  @conflict_provenance_errors ~w(
    sales_receipt_base_account_id_required
    sales_receipt_base_line_key_duplicate
    sales_receipt_base_line_key_missing
    sales_receipt_base_line_key_unstable
    sales_receipt_base_schema_unsupported
    sales_receipt_dependency_evidence_invalid
    sales_receipt_dependency_verification_required
  )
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
  @lifecycle_conflict_messages ["can only", "cannot void", "already voided"]

  def index(conn, params) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor
    pagination_params = %{limit: limit, offset: offset} = H.pagination_params(params)

    with {:ok, sort} <- H.sort_param(params, @sort_fields, inserted_at: :desc),
         {:ok, query} <-
           SalesReceiptsControllerQuery.build_index_query(params, %{limit: limit, offset: offset}) do
      query = H.apply_sort(query, sort)

      {records, pagination} =
        H.read_page!(query, pagination_params, actor: actor, tenant: tenant_id)

      payloads = SalesReceiptsControllerPayloads.fetch_latest_payloads(records, tenant_id, actor)

      conn
      |> put_status(:ok)
      |> json(
        H.serialize_projected_list(
          records,
          @object_name,
          fn record ->
            SalesReceiptsControllerProjection.project_sales_receipt(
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

    case SalesReceipt
         |> filter(id == ^id)
         |> SalesReceiptsControllerQuery.load_relationships()
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Sales receipt not found"}}

      {:ok, record} ->
        payload =
          SalesReceiptsControllerPayloads.fetch_latest_payload(record.id, tenant_id, actor)

        projection =
          SalesReceiptsControllerProjection.project_sales_receipt(record, payload)

        conn
        |> put_status(:ok)
        |> json(H.serialize_projected_record(record, @object_name, projection))

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch sales receipt"}}
    end
  end

  def create(conn, params) do
    tenant = conn.assigns.current_tenant
    actor = conn.assigns.actor

    payload = Params.normalize_create_payload(params, "api")

    result =
      with {:ok, provenance} <- actor_provenance(conn, :create),
           {:ok, calculation} <-
             TransactionCalculator.calculate(
               tenant_id: tenant.id,
               entity_type: "SalesReceipt",
               operation: "create",
               draft: payload,
               actor: actor,
               mode: :save
             ),
           {:ok, payload} <-
             TransactionCalculator.enrich_transaction_payload(payload, calculation) do
        SalesReceiptWorkflow.process(tenant, payload,
          actor: actor,
          actor_provenance: provenance,
          quarantine?: false
        )
      end

    case result do
      {:ok, %{document_id: id}} ->
        render_sales_receipt(conn, :created, tenant.id, actor, id)

      {:error, {:invalid_payload, errors, _meta}} ->
        {:error, {:invalid_payload, errors}}

      {:error, %{} = calculation} ->
        {:error,
         {:invalid_payload,
          Map.get(calculation, "errors", []) ++ Map.get(calculation, "conflicts", [])}}

      {:error, reason} ->
        mutation_error(reason)
    end
  end

  def update(conn, %{"id" => id} = params) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor

    case SalesReceipt
         |> filter(id == ^id)
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Sales receipt not found"}}

      {:ok, record} ->
        latest_payload =
          SalesReceiptsControllerPayloads.fetch_latest_payload(record.id, tenant_id, actor)

        payload = Params.normalize_update_payload(record, latest_payload, params)

        with {:ok, provenance} <-
               actor_provenance(conn, :update, target_document_id: record.id),
             {:ok, %{document_id: updated_id}} <-
               SalesReceiptWorkflow.process(conn.assigns.current_tenant, payload,
                 actor: actor,
                 actor_provenance: provenance,
                 quarantine?: false
               ) do
          render_sales_receipt(conn, :ok, tenant_id, actor, updated_id)
        else
          {:error, reason} -> mutation_error(reason)
        end

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch sales receipt"}}
    end
  end

  def delete(conn, %{"id" => id}) do
    semantic_action(conn, id, :delete)
  end

  def submit(conn, %{"id" => id}) do
    semantic_action(conn, id, :submit)
  end

  def approve(conn, %{"id" => id}) do
    semantic_action(conn, id, :approve)
  end

  def reject(conn, %{"id" => id}) do
    semantic_action(conn, id, :reject)
  end

  def void(conn, %{"id" => id}) do
    semantic_action(conn, id, :void)
  end

  defp semantic_action(conn, id, action) do
    tenant = conn.assigns.current_tenant
    actor = conn.assigns.actor

    with {:receipt, {:ok, %SalesReceipt{} = receipt}} <-
           {:receipt,
            SalesReceipt
            |> filter(id == ^id)
            |> Ash.read_one(actor: actor, tenant: tenant.id)},
         {:ok, provenance} <-
           actor_provenance(conn, action, target_document_id: receipt.id),
         {:ok, updated} <-
           SalesReceiptWorkflow.perform_action(tenant, receipt, action,
             actor: actor,
             actor_provenance: provenance,
             quarantine?: false
           ) do
      if action == :delete do
        conn
        |> put_status(:ok)
        |> json(H.serialize_deleted_object(updated.id, @object_name, :tombstoned))
      else
        render_sales_receipt(conn, :ok, tenant.id, actor, updated.id)
      end
    else
      {:receipt, {:ok, nil}} -> {:error, {:not_found, "Sales receipt not found"}}
      {:receipt, {:error, _reason}} -> {:error, {:server_error, "Failed to fetch sales receipt"}}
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
            idempotency_scope: "sales_receipt:api:command",
            idempotency_key: command_key,
            correlation_id: request_id,
            executor_id: "BackfillWeb.Api.SalesReceipts.Controller:#{action}"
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
    do: sales_receipt_conflict_error()

  defp mutation_error({:invalid_provenance, reason})
       when reason in @conflict_provenance_errors,
       do: sales_receipt_conflict_error()

  defp mutation_error(reason) when reason in @input_errors,
    do: sales_receipt_input_error()

  defp mutation_error({:invalid_provenance, reason})
       when reason in @input_provenance_errors,
       do: sales_receipt_input_error()

  defp mutation_error(%Ash.Error.Invalid{} = detail),
    do: {:error, {:invalid_payload, H.format_ash_error(detail)}}

  defp mutation_error(%{message: reason}) do
    cond do
      reason in @conflict_messages ->
        sales_receipt_conflict_error()

      reason in @input_messages ->
        sales_receipt_input_error()

      is_binary(reason) and String.contains?(reason, @lifecycle_conflict_messages) ->
        {:error, {:conflict, "Sales receipt lifecycle action is not valid for its current state"}}

      true ->
        sales_receipt_server_error()
    end
  end

  defp mutation_error({:processing_failed, %{detail: detail}}),
    do: mutation_error(detail)

  defp mutation_error({:processing_failed, %{reason: reason}}),
    do: mutation_error(reason)

  defp mutation_error({:processing_failed, _detail}), do: sales_receipt_server_error()
  defp mutation_error(_reason), do: sales_receipt_server_error()

  defp sales_receipt_conflict_error,
    do:
      {:error,
       {:conflict, "Sales receipt command conflicts with its accepted identity or current head"}}

  defp sales_receipt_input_error,
    do:
      {:error,
       {:invalid_payload,
        %{
          base:
            "Sales receipt references and line details must resolve exactly within the authenticated tenant"
        }}}

  defp sales_receipt_server_error,
    do: {:error, {:server_error, "Failed to record Sales receipt mutation atomically"}}

  defp render_sales_receipt(conn, status, tenant_id, actor, id) do
    case SalesReceipt
         |> filter(id == ^id)
         |> SalesReceiptsControllerQuery.load_relationships()
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Sales receipt not found"}}

      {:ok, record} ->
        payload =
          SalesReceiptsControllerPayloads.fetch_latest_payload(record.id, tenant_id, actor)

        conn
        |> put_status(status)
        |> json(
          H.serialize_projected_record(
            record,
            @object_name,
            SalesReceiptsControllerProjection.project_sales_receipt(record, payload)
          )
        )

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch sales receipt"}}
    end
  end
end
