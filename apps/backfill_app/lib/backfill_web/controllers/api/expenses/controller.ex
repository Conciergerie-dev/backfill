# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Expenses.Controller do
  @moduledoc """
  API controller for expense management.
  """
  use BackfillWeb, :controller

  plug(
    BackfillWeb.Plugs.RequireScope,
    [scope: "finance:write"]
    when action in [:create, :update, :delete, :submit, :approve, :reject, :void]
  )

  plug(BackfillWeb.Plugs.Idempotency)

  import Ash.Query

  alias Backfill.Domains.Finance
  alias Backfill.Inbound.Finance.ExpenseWorkflow
  alias Backfill.Resources.Finance.Expense
  alias BackfillWeb.Api.ControllerHelpers, as: H
  alias BackfillWeb.Api.Expenses.Params, as: Params
  alias BackfillWeb.Api.Expenses.Payloads, as: ExpensesControllerPayloads
  alias BackfillWeb.Api.Expenses.Projection, as: ExpensesControllerProjection
  alias BackfillWeb.Api.Expenses.Query, as: ExpensesControllerQuery

  action_fallback(BackfillWeb.Api.FallbackController)
  @object_name "expense"
  @receipt_storage_path_error "receipt_storage_path cannot be set directly. Upload receipts through POST /v1/attachments."
  @sort_fields %{
    "created_at" => :inserted_at,
    "document_date" => :document_date,
    "status" => :approval_status,
    "updated_at" => :updated_at
  }

  def index(conn, params) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor
    pagination_params = %{limit: limit, offset: offset} = H.pagination_params(params)

    with {:ok, sort} <- H.sort_param(params, @sort_fields, inserted_at: :desc),
         {:ok, query} <-
           ExpensesControllerQuery.build_index_query(params, %{limit: limit, offset: offset}) do
      query = H.apply_sort(query, sort)

      {records, pagination} =
        H.read_page!(query, pagination_params, actor: actor, tenant: tenant_id)

      payloads = ExpensesControllerPayloads.fetch_latest_payloads(records, tenant_id, actor)

      conn
      |> put_status(:ok)
      |> json(
        H.serialize_projected_list(
          records,
          @object_name,
          fn record ->
            ExpensesControllerProjection.project_expense(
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

    case Expense
         |> filter(id == ^id)
         |> ExpensesControllerQuery.load_relationships()
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Expense not found"}}

      {:ok, record} ->
        payload = ExpensesControllerPayloads.fetch_latest_payload(record.id, tenant_id, actor)

        projection =
          ExpensesControllerProjection.project_expense(record, payload)

        conn
        |> put_status(:ok)
        |> json(H.serialize_projected_record(record, @object_name, projection))

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch expense"}}
    end
  end

  def create(_conn, %{"receipt_storage_path" => _path}) do
    {:error, {:bad_request, @receipt_storage_path_error}}
  end

  def create(conn, params) do
    tenant = conn.assigns.current_tenant
    actor = conn.assigns.actor

    with {:ok, provenance} <- actor_provenance(conn, :create) do
      payload =
        params
        |> Params.normalize_create_payload("api", generate_id?: false)
        |> Map.put_new("status", "draft")

      case ExpenseWorkflow.process(tenant, payload,
             actor: actor,
             actor_provenance: provenance
           ) do
        {:ok, %{document_id: id}} ->
          render_expense(conn, :created, tenant.id, actor, id)

        {:error, {:invalid_payload, errors, _meta}} ->
          {:error, {:invalid_payload, errors}}

        {:error, {:processing_failed, %{reason: reason}}} ->
          {:error, {:server_error, reason}}

        {:error, reason} ->
          {:error, {:server_error, inspect(reason)}}
      end
    end
  end

  def update(_conn, %{"receipt_storage_path" => _path}) do
    {:error, {:bad_request, @receipt_storage_path_error}}
  end

  def update(conn, %{"id" => id} = params) do
    tenant_id = conn.assigns.current_tenant.id
    actor = conn.assigns.actor

    case Expense
         |> filter(id == ^id)
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Expense not found"}}

      {:ok, record} ->
        latest_payload =
          ExpensesControllerPayloads.fetch_latest_payload(record.id, tenant_id, actor)

        payload = Params.normalize_update_payload(record, latest_payload, params)
        receipt_attrs = params |> Params.normalize_update_params() |> receipt_attrs()

        with {:ok, provenance} <-
               actor_provenance(conn, :update, target_document_id: record.id),
             {:ok, %{document_id: id}} <-
               ExpenseWorkflow.process(conn.assigns.current_tenant, payload,
                 actor: actor,
                 actor_provenance: provenance
               ),
             :ok <- maybe_update_receipt(id, receipt_attrs, tenant_id, actor) do
          render_expense(conn, :ok, tenant_id, actor, id)
        else
          {:error, {:invalid_idempotency_key, _message} = error} ->
            {:error, error}

          {:error, {:invalid_payload, errors, _meta}} ->
            {:error, {:invalid_payload, errors}}

          {:error, {:processing_failed, detail}} ->
            {:error, {:invalid_payload, H.format_ash_error(detail)}}

          {:error, :expense_head_missing} ->
            {:error,
             {:conflict,
              "Expense cannot be updated until its canonical version history is available"}}

          {:error, reason}
          when reason in [
                 :expense_update_target_missing,
                 :expense_update_locator_missing,
                 :expense_update_target_mismatch
               ] ->
            {:error,
             {:conflict, "Expense update target no longer matches its canonical identity"}}

          {:error, error} ->
            {:error, {:invalid_payload, H.format_ash_error(error)}}
        end

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch expense"}}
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

    with {:expense, {:ok, %Expense{} = expense}} <-
           {:expense,
            Expense
            |> filter(id == ^id)
            |> Ash.read_one(actor: actor, tenant: tenant.id)},
         {:ok, provenance} <-
           actor_provenance(conn, action, target_document_id: expense.id),
         {:ok, updated} <-
           ExpenseWorkflow.perform_action(tenant, expense, action, %{},
             actor: actor,
             actor_provenance: provenance
           ) do
      case action do
        :delete ->
          conn
          |> put_status(:ok)
          |> json(H.serialize_deleted_object(updated.id, @object_name, :tombstoned))

        _lifecycle_action ->
          render_expense(conn, :ok, tenant.id, actor, updated.id)
      end
    else
      {:expense, {:ok, nil}} ->
        {:error, {:not_found, "Expense not found"}}

      {:expense, {:error, _reason}} ->
        {:error, {:server_error, "Failed to fetch expense"}}

      {:error, {:invalid_idempotency_key, _message} = error} ->
        {:error, error}

      {:error, reason} ->
        semantic_action_error(reason, action)
    end
  end

  defp semantic_action_error(:expense_action_state_invalid, action),
    do: {:error, {:conflict, "Expense cannot #{action} from its current lifecycle state"}}

  defp semantic_action_error(:expense_head_missing, _action),
    do: {:error, {:conflict, "Expense action requires an exact current canonical version head"}}

  defp semantic_action_error(reason, _action)
       when reason in [
              :expense_action_target_missing,
              :expense_update_target_missing,
              :expense_update_locator_missing,
              :expense_update_target_mismatch,
              :expected_base_reference_invalid,
              :expected_base_content_hash_mismatch
            ],
       do: {:error, {:conflict, "Expense action target no longer matches its canonical identity"}}

  defp semantic_action_error(:expense_action_identity_mismatch, _action),
    do: {:error, {:bad_request, "Expense action identity does not match the requested route"}}

  defp semantic_action_error({:processing_failed, detail}, _action) do
    message = inspect(detail)

    cond do
      String.contains?(message, "stale_expected_base") ->
        {:error, {:conflict, "Expense changed after the action's canonical base was accepted"}}

      String.contains?(message, "approval_status") ->
        {:error, {:conflict, message}}

      true ->
        {:error, {:server_error, "Failed to record Expense action atomically"}}
    end
  end

  defp semantic_action_error(reason, _action),
    do: {:error, {:server_error, "Failed to record Expense action: #{inspect(reason)}"}}

  defp actor_provenance(conn, action, opts \\ []) do
    request_id = conn |> get_resp_header("x-request-id") |> List.first()

    if is_binary(request_id) do
      case H.command_idempotency_key(request_id, get_req_header(conn, "idempotency-key")) do
        {:ok, command_key} ->
          provenance = [
            surface: :api,
            action: action,
            idempotency_key: command_key,
            correlation_id: request_id,
            executor_id: "BackfillWeb.Api.Expenses.Controller:#{action}"
          ]

          {:ok, Keyword.merge(provenance, Keyword.take(opts, [:target_document_id]))}

        {:error, message} ->
          {:error, {:invalid_idempotency_key, message}}
      end
    else
      {:error, {:server_error, "Authenticated API request identity is required"}}
    end
  end

  defp receipt_attrs(attrs) do
    Map.take(attrs, [
      :receipt_url,
      :receipt_filename,
      :receipt_content_type
    ])
  end

  defp maybe_update_receipt(_id, attrs, _tenant_id, _actor) when map_size(attrs) == 0, do: :ok

  defp maybe_update_receipt(id, attrs, tenant_id, actor) do
    with {:ok, expense} <- Finance.get_expense(id, tenant: tenant_id, actor: actor),
         {:ok, _expense} <-
           Finance.attach_expense_receipt(expense, attrs, tenant: tenant_id, actor: actor) do
      :ok
    end
  end

  defp render_expense(conn, status, tenant_id, actor, id) do
    case Expense
         |> filter(id == ^id)
         |> ExpensesControllerQuery.load_relationships()
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {:not_found, "Expense not found"}}

      {:ok, record} ->
        payload = ExpensesControllerPayloads.fetch_latest_payload(record.id, tenant_id, actor)

        conn
        |> put_status(status)
        |> json(
          H.serialize_projected_record(
            record,
            @object_name,
            ExpensesControllerProjection.project_expense(record, payload)
          )
        )

      {:error, _} ->
        {:error, {:server_error, "Failed to fetch expense"}}
    end
  end
end
