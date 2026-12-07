# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.VendorBills.Controller do
  @moduledoc """
  API controller for vendor bill management.
  """
  use BackfillWeb, :controller

  plug(
    BackfillWeb.Plugs.RequireScope,
    [scope: "finance:write"]
    when action in [:create, :update, :delete, :submit, :approve, :reject, :void]
  )

  plug(BackfillWeb.Plugs.Idempotency)

  import Ash.Query

  alias Backfill.Inbound.Finance.VendorBillWorkflow
  alias Backfill.Resources.Finance.VendorBill
  alias BackfillWeb.Api.ControllerHelpers, as: H
  alias BackfillWeb.Api.VendorBills.Payloads, as: VendorBillsControllerPayloads
  alias BackfillWeb.Api.VendorBills.Projection, as: VendorBillsControllerProjection
  alias BackfillWeb.Api.VendorBills.Query, as: VendorBillsControllerQuery
  alias BackfillWeb.Api.VendorBills.Params, as: Params

  action_fallback(BackfillWeb.Api.FallbackController)
  @object_name "vendor_bill"
  @sort_fields %{
    "created_at" => :inserted_at,
    "document_date" => :document_date,
    "status" => :approval_status,
    "updated_at" => :updated_at
  }
  @input_errors [
    :vendor_bill_account_dependency_invalid,
    :vendor_bill_account_id_invalid,
    :vendor_bill_actor_provenance_required,
    :vendor_bill_create_target_not_allowed,
    :vendor_bill_dependency_payload_missing,
    :vendor_bill_update_target_required,
    :vendor_bill_vendor_dependency_ambiguous,
    :vendor_bill_vendor_dependency_missing
  ]
  @input_provenance_errors ~w(
    vendor_bill_account_id_invalid
    vendor_bill_account_id_required
    vendor_bill_command_schema_unsupported
    vendor_bill_header_schema_unsupported
    vendor_bill_line_key_duplicate
    vendor_bill_line_key_missing
    vendor_bill_line_key_unstable
    vendor_bill_line_schema_unsupported
    vendor_bill_lines_schema_unsupported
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
    :stale_expected_base,
    :vendor_bill_account_dependency_changed,
    :vendor_bill_action_identity_mismatch,
    :vendor_bill_action_state_invalid,
    :vendor_bill_busy,
    :vendor_bill_create_locator_conflict,
    :vendor_bill_has_settlements,
    :vendor_bill_provenance_context_conflict,
    :vendor_bill_total_below_live_payment,
    :vendor_bill_vendor_dependency_changed
  ]
  @conflict_provenance_errors ~w(
    vendor_bill_base_account_id_required
    vendor_bill_base_line_key_duplicate
    vendor_bill_base_line_key_missing
    vendor_bill_base_line_key_unstable
    vendor_bill_base_schema_unsupported
    vendor_bill_dependency_evidence_invalid
    vendor_bill_dependency_verification_required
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
           VendorBillsControllerQuery.build_index_query(params, %{limit: limit, offset: offset}) do
      query = H.apply_sort(query, sort)

      {records, pagination} =
        H.read_page!(query, pagination_params, actor: actor, tenant: tenant_id)

      payloads = VendorBillsControllerPayloads.fetch_latest_payloads(records, tenant_id, actor)

      conn
      |> put_status(:ok)
      |> json(
        H.serialize_projected_list(
          records,
          @object_name,
          fn record ->
            VendorBillsControllerProjection.project_vendor_bill(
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

    case VendorBill
         |> filter(id == ^id)
         |> VendorBillsControllerQuery.load_relationships()
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Vendor bill not found"}}

      {:ok, record} ->
        payload =
          VendorBillsControllerPayloads.fetch_latest_payload(record.id, tenant_id, actor)

        projection =
          VendorBillsControllerProjection.project_vendor_bill(record, payload)

        conn
        |> put_status(:ok)
        |> json(H.serialize_projected_record(record, @object_name, projection))

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch vendor bill"}}
    end
  end

  def create(conn, params) do
    tenant = conn.assigns.current_tenant
    actor = conn.assigns.actor

    payload = Params.normalize_create_payload(params, "api")

    result =
      with {:ok, provenance} <- actor_provenance(conn, :create) do
        VendorBillWorkflow.process(tenant, payload,
          actor: actor,
          actor_provenance: provenance,
          quarantine?: false
        )
      end

    case result do
      {:ok, %{document_id: id}} ->
        render_vendor_bill(conn, :created, tenant.id, actor, id)

      {:error, {:invalid_payload, errors, _meta}} ->
        {:error, {:invalid_payload, errors}}

      {:error, reason} ->
        mutation_error(reason)
    end
  end

  def update(conn, %{"id" => id} = params) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor

    with :ok <- Params.validate_update_params(params),
         {:bill, {:ok, %VendorBill{} = record}} <-
           {:bill,
            VendorBill
            |> filter(id == ^id)
            |> Ash.read_one(actor: actor, tenant: tenant_id)},
         latest_payload =
           VendorBillsControllerPayloads.fetch_latest_payload(record.id, tenant_id, actor),
         {:ok, provenance} <-
           actor_provenance(conn, :update, target_document_id: record.id),
         {:ok, accepted_payload} <-
           VendorBillWorkflow.retry_update_payload(conn.assigns.current_tenant, record,
             actor: actor,
             actor_provenance: provenance
           ),
         payload = update_request_payload(record, accepted_payload, latest_payload, params),
         {:ok, %{document_id: updated_id}} <-
           VendorBillWorkflow.process(conn.assigns.current_tenant, payload,
             actor: actor,
             actor_provenance: provenance,
             quarantine?: false
           ) do
      render_vendor_bill(conn, :ok, tenant_id, actor, updated_id)
    else
      {:bill, {:ok, nil}} -> {:error, {:not_found, "Vendor bill not found"}}
      {:bill, {:error, _reason}} -> {:error, {:server_error, "Failed to fetch vendor bill"}}
      {:error, reason} -> mutation_error(reason)
    end
  end

  defp update_request_payload(record, nil, latest_payload, params),
    do: Params.normalize_update_payload(record, latest_payload, params)

  defp update_request_payload(record, accepted_payload, _latest_payload, params),
    do: Params.normalize_retry_payload(record, accepted_payload, params)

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

    with {:bill, {:ok, %VendorBill{} = bill}} <-
           {:bill,
            VendorBill
            |> filter(id == ^id)
            |> Ash.read_one(actor: actor, tenant: tenant.id)},
         {:ok, provenance} <-
           actor_provenance(conn, action, target_document_id: bill.id),
         {:ok, updated} <-
           VendorBillWorkflow.process(tenant, bill,
             actor: actor,
             actor_provenance: provenance,
             quarantine?: false
           ) do
      if action == :delete do
        conn
        |> put_status(:ok)
        |> json(H.serialize_deleted_object(updated.id, @object_name, :tombstoned))
      else
        render_vendor_bill(conn, :ok, tenant.id, actor, updated.id)
      end
    else
      {:bill, {:ok, nil}} -> {:error, {:not_found, "Vendor bill not found"}}
      {:bill, {:error, _reason}} -> {:error, {:server_error, "Failed to fetch vendor bill"}}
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
            idempotency_scope: "vendor_bill:api:command",
            idempotency_key: command_key,
            correlation_id: request_id,
            executor_id: "BackfillWeb.Api.VendorBills.Controller:#{action}"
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
    do: vendor_bill_conflict_error()

  defp mutation_error({:invalid_provenance, reason})
       when reason in @conflict_provenance_errors,
       do: vendor_bill_conflict_error()

  defp mutation_error(reason) when reason in @input_errors,
    do: vendor_bill_input_error()

  defp mutation_error({:invalid_provenance, reason})
       when reason in @input_provenance_errors,
       do: vendor_bill_input_error()

  defp mutation_error(%Ash.Error.Invalid{} = detail),
    do: {:error, {:invalid_payload, H.format_ash_error(detail)}}

  defp mutation_error(%{message: reason}) do
    cond do
      reason in @conflict_messages ->
        vendor_bill_conflict_error()

      reason in @input_messages ->
        vendor_bill_input_error()

      is_binary(reason) and String.contains?(reason, @lifecycle_conflict_messages) ->
        {:error, {:conflict, "Vendor bill lifecycle action is not valid for its current state"}}

      true ->
        vendor_bill_server_error()
    end
  end

  defp mutation_error({:processing_failed, %{detail: detail}}),
    do: mutation_error(detail)

  defp mutation_error({:processing_failed, %{reason: reason}}),
    do: mutation_error(reason)

  defp mutation_error({:processing_failed, _detail}), do: vendor_bill_server_error()
  defp mutation_error(_reason), do: vendor_bill_server_error()

  defp vendor_bill_conflict_error,
    do:
      {:error,
       {:conflict, "Vendor bill command conflicts with its accepted identity or current head"}}

  defp vendor_bill_input_error,
    do:
      {:error,
       {:invalid_payload,
        %{
          base:
            "Vendor bill references and line details must resolve exactly within the authenticated tenant"
        }}}

  defp vendor_bill_server_error,
    do: {:error, {:server_error, "Failed to record vendor bill mutation atomically"}}

  defp render_vendor_bill(conn, status, tenant_id, actor, id) do
    case VendorBill
         |> filter(id == ^id)
         |> VendorBillsControllerQuery.load_relationships()
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Vendor bill not found"}}

      {:ok, record} ->
        payload = VendorBillsControllerPayloads.fetch_latest_payload(record.id, tenant_id, actor)

        conn
        |> put_status(status)
        |> json(
          H.serialize_projected_record(
            record,
            @object_name,
            VendorBillsControllerProjection.project_vendor_bill(record, payload)
          )
        )

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch vendor bill"}}
    end
  end
end
