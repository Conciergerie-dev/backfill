# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Quarantine do
  @moduledoc """
  Manages quarantined workflow payloads that failed validation or processing.

  Provides functions for creating, listing, resolving, and retrying quarantined items.
  """
  alias Ash.Changeset
  alias Backfill.Actor
  alias Backfill.Documents.Hash
  alias Backfill.Domains.Inbox
  alias Backfill.Errors.UserMessage
  alias Backfill.Provenance.GlMutationRegistry
  alias Backfill.Quarantine.ErrorFormatter
  alias Backfill.Repo
  alias Backfill.Resources.{QuarantineRecord, Tenant}
  alias Ecto.Adapters.SQL

  require Ash.Query
  require Logger

  @active_quarantine_statuses [:open, :investigating]
  @quarantine_spike_threshold 5
  @quarantine_spike_window_seconds 3600

  @doc """
  Creates a new quarantine record.

  ## Examples

      iex> create(%{workflow: "stripe.invoice", reason: "validation_error", payload: %{}, tenant_id: tenant_id})
      {:ok, %QuarantineRecord{}}
  """
  def create(attrs) do
    tenant_id = get_attr(attrs, :tenant_id)
    payload_hash = attrs |> get_attr(:payload) |> payload_hash()
    attrs = put_payload_hash(attrs, payload_hash)
    dedup = dedup_attrs(attrs, tenant_id, payload_hash)

    create_or_record_recurrence(attrs, tenant_id, dedup)
  end

  @doc """
  Gets a quarantine record by ID, raising if not found.

  ## Examples

      iex> get!("123e4567-e89b-12d3-a456-426614174000")
      %QuarantineRecord{}
  """
  def get!(id, opts \\ []) do
    tenant_id = Keyword.get(opts, :tenant) || Keyword.get(opts, :tenant_id)
    actor = Keyword.get(opts, :actor)

    QuarantineRecord
    |> Ash.get!(id, read_opts(tenant_id, actor))
  end

  @doc """
  Lists quarantine records with optional filters.

  ## Options

    * `:status` - Filter by status (:open, :investigating, :resolved, :failed)
    * `:workflow` - Filter by workflow name
    * `:tenant_id` - Filter by tenant ID
    * `:import_job_id` - Filter by import job ID

  ## Examples

      iex> list(status: :open)
      [%QuarantineRecord{}, ...]

      iex> list(status: :open, workflow: "stripe.invoice")
      [%QuarantineRecord{}, ...]
  """
  def list(opts \\ []) do
    tenant_id = Keyword.get(opts, :tenant_id)

    read_opts =
      if tenant_id, do: [tenant: tenant_id, authorize?: false], else: [authorize?: false]

    QuarantineRecord
    |> Ash.Query.for_read(:list, %{
      status: Keyword.get(opts, :status),
      workflow: Keyword.get(opts, :workflow),
      tenant_id: tenant_id,
      import_job_id: Keyword.get(opts, :import_job_id)
    })
    |> Ash.read!(read_opts)
  end

  @doc """
  Marks a quarantine record as resolved.

  Also resolves the associated inbox task if one exists.

  ## Examples

      iex> resolve!(record, %{resolved_by: "admin@example.com", resolution: "Fixed manually"})
      {:ok, %QuarantineRecord{status: :resolved}}
  """
  def resolve!(record, attrs, opts \\ []) do
    update_record_and_sync_inbox(record, :resolve, attrs, opts, &resolve_associated_inbox_task/2)
  end

  @doc """
  Marks a quarantine record as investigating.

  ## Examples

      iex> mark_investigating!(record)
      {:ok, %QuarantineRecord{status: :investigating}}
  """
  def mark_investigating!(record, opts \\ []) do
    update_record(record, :mark_investigating, %{}, opts)
  end

  @doc """
  Marks a quarantine record as failed.

  Also dismisses the associated inbox task if one exists.

  ## Examples

      iex> mark_failed!(record, %{resolved_by: "admin@example.com", resolution: "Unable to fix"})
      {:ok, %QuarantineRecord{status: :failed}}
  """
  def mark_failed!(record, attrs, opts \\ []) do
    update_record_and_sync_inbox(
      record,
      :mark_failed,
      attrs,
      opts,
      &dismiss_associated_inbox_task/2
    )
  end

  @doc """
  Retries processing a quarantined record by re-running its workflow.

  Returns the workflow result and marks the record as resolved if successful,
  or records retry metadata on the original record if it fails again.

  ## Examples

      iex> retry!(record)
      {:ok, result}

      iex> retry!(record)
      {:error, reason}
  """
  def retry!(record, opts \\ []) do
    %QuarantineRecord{workflow: workflow, payload: payload, tenant_id: tenant_id} = record
    actor = Keyword.get(opts, :actor)

    Logger.info("[Quarantine] Retrying workflow #{workflow} for record #{record.id}")

    result =
      case retry_route(workflow) do
        {:error, _reason} = error ->
          error

        route ->
          tenant = Tenant |> Ash.get!(tenant_id, ash_action_opts(tenant_id, actor))
          run_retry_route(route, tenant, payload, workflow, opts)
      end

    case result do
      {:ok, _} = success ->
        resolve_success(record, success, "Successfully retried", opts)

      {:error, reason} = error
      when reason in [:retired_generic_invoice_connector, :gl_mutation_replay_retired] ->
        error

      {:error, reason} = error ->
        record_retry_attempt(record, reason, opts)

        Logger.warning(
          "[Quarantine] Retry failed for record #{record.id}: #{retry_error_message(reason)}"
        )

        error
    end
  end

  @doc """
  Returns whether a quarantine record or workflow name can be retried automatically.
  """
  def retryable?(%QuarantineRecord{workflow: workflow}), do: retryable?(workflow)

  def retryable?(workflow) when is_binary(workflow) do
    case retry_route(workflow) do
      {:inbound, _workflow_module} -> true
      {:error, _reason} -> false
    end
  end

  def retryable?(_), do: false

  @doc "Returns whether the workflow is a retired GL replay surface."
  def gl_replay_retired?(%QuarantineRecord{workflow: workflow}),
    do: gl_replay_retired?(workflow)

  def gl_replay_retired?(workflow) when is_binary(workflow) do
    match?({:error, :gl_mutation_replay_retired}, retry_route(workflow))
  end

  def gl_replay_retired?(_workflow), do: false

  @doc """
  Resubmits a quarantined record using an edited payload.

  Uses the same workflow routing as `retry!/2`, but always disables new
  quarantine creation. On success, the original record is resolved.
  """
  def resubmit!(record, edited_payload, opts \\ []) do
    %QuarantineRecord{workflow: workflow, tenant_id: tenant_id} = record
    actor = Keyword.get(opts, :actor)

    Logger.info("[Quarantine] Resubmitting workflow #{workflow} for record #{record.id}")

    result =
      case retry_route(workflow) do
        {:error, _reason} = error ->
          error

        route ->
          tenant = Tenant |> Ash.get!(tenant_id, ash_action_opts(tenant_id, actor))
          run_retry_route(route, tenant, edited_payload, workflow, opts)
      end

    case result do
      {:ok, _} = success ->
        resolve_success(record, success, "Resubmitted with edited payload", opts)

      {:error, {:invalid_payload, errors, _meta}} ->
        record_retry_attempt(record, {:invalid_payload, errors}, opts)
        {:error, {:invalid_payload, errors}}

      {:error, {:invalid_payload, errors}} = error ->
        record_retry_attempt(record, {:invalid_payload, errors}, opts)
        error

      {:error, reason} = error
      when reason in [
             :unsupported_workflow,
             :invalid_workflow_name,
             :legacy_import_retry_retired,
             :retired_generic_invoice_connector,
             :gl_mutation_replay_retired
           ] ->
        error

      {:error, reason} = error ->
        record_retry_attempt(record, reason, opts)

        Logger.warning(
          "[Quarantine] Resubmit failed for record #{record.id}: #{retry_error_message(reason)}"
        )

        error
    end
  end

  @doc """
  Translates retry error reasons to short user-facing messages.
  """
  def retry_error_message(:legacy_import_retry_retired) do
    "Import retries are no longer supported - fix the record at the source and re-run the import"
  end

  def retry_error_message(:retired_generic_invoice_connector) do
    "The generic Invoice connector is retired; this historical item remains available for review but cannot be replayed"
  end

  def retry_error_message(:gl_mutation_replay_retired) do
    "This historical GL mutation remains available for review but cannot be replayed without authenticated host evidence"
  end

  def retry_error_message(reason)
      when reason in [:unsupported_workflow, :invalid_workflow_name] do
    "This item can't be retried automatically"
  end

  def retry_error_message({reason, errors})
      when reason in [:invalid_payload, :validation_error, "invalid_payload", "validation_error"] and
             is_map(errors) do
    ErrorFormatter.summary(to_string(reason), %{errors: errors})
  end

  def retry_error_message({:invalid_account_refs, errors}) when is_map(errors) do
    ErrorFormatter.summary("invalid_payload", %{errors: errors})
  end

  def retry_error_message({:processing_failed, %{reason: "persistence_failed"}}) do
    "Retry failed while saving the record"
  end

  def retry_error_message({:processing_failed, %{reason: "processing_error"}}) do
    "Retry failed while processing the record"
  end

  def retry_error_message(_reason) do
    "Retry failed. Review the record details and try again."
  end

  @doc """
  Resolves all open quarantine records for a tenant.

  ## Examples

      iex> resolve_all_open(tenant_id, "Bulk cleared from settings")
      {:ok, 5}
  """
  def resolve_all_open(tenant_id, resolution, opts \\ []) do
    actor = Keyword.get(opts, :actor)

    Repo.transaction(fn ->
      Repo.put_tenant(tenant_id)

      tenant_id
      |> read_open_records(actor)
      |> resolve_open_records_or_rollback(actor, resolution, opts)
    end)
    |> Repo.unwrap_transaction()
  end

  @doc """
  Retries multiple quarantine records in bulk.

  Returns a map with counts of successful and failed retries.

  ## Examples

      iex> bulk_retry!([record1, record2])
      %{success: 1, failed: 1, errors: [...]}
  """
  def bulk_retry!(records, opts \\ []) when is_list(records) do
    results =
      Enum.map(records, fn record ->
        case retry!(record, opts) do
          {:ok, _} -> {:success, record.id}
          {:error, reason} -> {:failed, record.id, reason}
        end
      end)

    successes =
      Enum.count(results, fn
        {:success, _id} -> true
        _ -> false
      end)

    failures =
      Enum.count(results, fn
        {:failed, _id, _reason} -> true
        _ -> false
      end)

    errors =
      for {:failed, id, reason} <- results do
        %{record_id: id, reason: reason, message: retry_error_message(reason)}
      end

    %{
      success: successes,
      failed: failures,
      errors: errors
    }
  end

  # Private functions

  # ---------------------------------------------------------------------------
  # Inbound Retry
  # ---------------------------------------------------------------------------

  @inbound_workflows %{
    "bank_transfer" => Backfill.Inbound.Finance.BankTransferWorkflow,
    "bill_payment" => Backfill.Inbound.Finance.BillPaymentWorkflow,
    "credit_memo" => Backfill.Inbound.Finance.CreditMemoWorkflow,
    "invoice" => Backfill.Inbound.Finance.InvoiceWorkflow,
    "customer" => Backfill.Inbound.Finance.CustomerWorkflow,
    "deposit" => Backfill.Inbound.Finance.DepositWorkflow,
    "expense" => Backfill.Inbound.Finance.ExpenseWorkflow,
    "payment" => Backfill.Inbound.Finance.PaymentWorkflow,
    "product" => Backfill.Inbound.Finance.ProductWorkflow,
    "purchase_order" => Backfill.Inbound.Finance.PurchaseOrderWorkflow,
    "quote" => Backfill.Inbound.Finance.QuoteWorkflow,
    "refund_receipt" => Backfill.Inbound.Finance.RefundReceiptWorkflow,
    "sales_receipt" => Backfill.Inbound.Finance.SalesReceiptWorkflow,
    "vendor_bill" => Backfill.Inbound.Finance.VendorBillWorkflow,
    "vendor_credit" => Backfill.Inbound.Finance.VendorCreditWorkflow
  }

  defp retry_inbound_workflow(workflow_module, tenant, payload, opts) do
    workflow_module.process(tenant, payload, workflow_opts(opts))
  end

  defp run_retry_route({:inbound, workflow_module}, tenant, payload, _workflow, opts) do
    retry_inbound_workflow(workflow_module, tenant, payload, opts)
  end

  defp run_retry_route({:error, reason}, _tenant, _payload, _workflow, _opts),
    do: {:error, reason}

  defp workflow_opts(opts) do
    case Keyword.get(opts, :actor) do
      nil -> [quarantine?: false]
      actor -> [quarantine?: false, actor: actor]
    end
  end

  defp put_payload_hash(attrs, nil), do: attrs
  defp put_payload_hash(attrs, payload_hash), do: Map.put(attrs, :payload_hash, payload_hash)

  defp dedup_attrs(attrs, tenant_id, payload_hash) do
    workflow = get_attr(attrs, :workflow)
    reason = get_attr(attrs, :reason)

    if active_status?(get_attr(attrs, :status) || :open) && tenant_id && workflow && reason &&
         payload_hash do
      %{tenant_id: tenant_id, workflow: workflow, reason: reason, payload_hash: payload_hash}
    end
  end

  defp create_or_record_recurrence(attrs, tenant_id, dedup_attrs) do
    case find_active_duplicate(dedup_attrs) do
      {:ok, %QuarantineRecord{} = record} ->
        record_recurrence(record)

      {:ok, nil} ->
        insert_quarantine_record(attrs, tenant_id, dedup_attrs)

      :skip ->
        insert_quarantine_record(attrs, tenant_id, dedup_attrs)

      {:error, _reason} = error ->
        error
    end
  end

  defp insert_quarantine_record(attrs, tenant_id, dedup) do
    opts = if tenant_id, do: [tenant: tenant_id, authorize?: false], else: [authorize?: false]

    result =
      QuarantineRecord
      |> Changeset.for_create(:create, attrs)
      |> Ash.create(opts)

    case result do
      {:ok, record} ->
        emit_quarantine_created_telemetry(record)
        maybe_notify_quarantine_spike(record)
        {:ok, record}

      {:error, _reason} = error ->
        case find_active_duplicate(dedup) do
          {:ok, %QuarantineRecord{} = record} -> record_recurrence(record)
          _ -> error
        end
    end
  end

  defp find_active_duplicate(nil), do: :skip

  defp find_active_duplicate(%{
         tenant_id: tenant_id,
         workflow: workflow,
         reason: reason,
         payload_hash: payload_hash
       }) do
    QuarantineRecord
    |> Ash.Query.filter(
      tenant_id == ^tenant_id and workflow == ^workflow and reason == ^reason and
        payload_hash == ^payload_hash and status in @active_quarantine_statuses
    )
    |> Ash.read_one(tenant: tenant_id, authorize?: false)
  end

  defp record_recurrence(record) do
    case update_record(record, :record_recurrence, %{}, []) do
      {:ok, updated_record} ->
        emit_quarantine_recurred_telemetry(updated_record)
        {:ok, updated_record}

      error ->
        error
    end
  end

  defp maybe_notify_quarantine_spike(%QuarantineRecord{
         tenant_id: tenant_id,
         workflow: workflow
       })
       when is_binary(tenant_id) and is_binary(workflow) do
    now = DateTime.utc_now()
    since = DateTime.add(now, -@quarantine_spike_window_seconds, :second)

    count =
      QuarantineRecord
      |> Ash.Query.filter(
        workflow == ^workflow and status in @active_quarantine_statuses and inserted_at >= ^since
      )
      |> Ash.count!(tenant: tenant_id, authorize?: false)

    if count >= @quarantine_spike_threshold and
         claim_notification_event_dedup?(tenant_id, workflow, count, now) do
      Backfill.Notifications.notify_admins!(tenant_id, %{
        type: :quarantine_spike,
        title: "Quarantine spike: #{workflow}",
        body:
          "#{count} #{workflow} items entered quarantine in the last hour. Review import errors before they block downstream workflows.",
        severity: :warning,
        link: "/inbox?type=import_error",
        metadata: %{
          workflow: workflow,
          quarantine_count: count,
          window_seconds: @quarantine_spike_window_seconds
        }
      })
    end
  end

  defp maybe_notify_quarantine_spike(_record), do: :ok

  defp claim_notification_event_dedup?(tenant_id, workflow, count, now) do
    window_start_unix =
      now
      |> DateTime.to_unix()
      |> div(@quarantine_spike_window_seconds)
      |> Kernel.*(@quarantine_spike_window_seconds)

    window_started_at = DateTime.from_unix!(window_start_unix)
    dedup_key = "quarantine_spike:#{workflow}:#{window_start_unix}"

    metadata =
      Jason.encode!(%{
        workflow: workflow,
        quarantine_count: count,
        threshold: @quarantine_spike_threshold,
        window_seconds: @quarantine_spike_window_seconds,
        window_started_at: DateTime.to_iso8601(window_started_at)
      })

    Repo.with_tenant(tenant_id, fn ->
      result =
        SQL.query!(
          Repo,
          """
          INSERT INTO notification_event_deduplications (
            tenant_id,
            dedup_key,
            metadata,
            inserted_at,
            updated_at
          )
          VALUES ($1::text::uuid, $2, $3::jsonb, now(), now())
          ON CONFLICT (tenant_id, dedup_key) DO NOTHING
          """,
          [tenant_id, dedup_key, metadata]
        )

      result.num_rows == 1
    end)
  end

  defp read_open_records(tenant_id, actor) do
    QuarantineRecord
    |> Ash.Query.for_read(:list, %{status: :open, tenant_id: tenant_id}, query_opts(actor))
    |> Ash.read(read_action_opts(tenant_id, actor))
  end

  defp resolve_open_records_or_rollback({:ok, records}, actor, resolution, opts) do
    case resolve_open_records(records, actor, resolution, opts) do
      {:ok, count} -> {:ok, count}
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp resolve_open_records_or_rollback({:error, reason}, _actor, _resolution, _opts) do
    Repo.rollback(reason)
  end

  defp resolve_open_records(records, actor, resolution, opts) do
    Enum.reduce_while(records, {:ok, 0}, fn record, {:ok, count} ->
      resolve_open_record(record, count, actor, resolution, opts)
    end)
  end

  defp resolve_open_record(record, count, actor, resolution, opts) do
    case resolve!(
           record,
           %{resolved_by: actor_label(actor), resolution: resolution},
           opts
         ) do
      {:ok, _record} -> {:cont, {:ok, count + 1}}
      {:error, reason} -> {:halt, {:error, reason}}
    end
  end

  defp retry_route(workflow) when is_binary(workflow) do
    case workflow do
      "generic.finance.invoice" ->
        {:error, :retired_generic_invoice_connector}

      _other ->
        case parse_workflow_name(workflow) do
          {:ok, provider, document_type} -> retry_route(provider, document_type)
          {:error, :invalid_workflow_name} -> {:error, :invalid_workflow_name}
        end
    end
  end

  defp retry_route("inbound", document_type) do
    if gl_document_type?(document_type) do
      {:error, :gl_mutation_replay_retired}
    else
      case Map.fetch(@inbound_workflows, document_type) do
        {:ok, workflow_module} -> {:inbound, workflow_module}
        :error -> {:error, :unsupported_workflow}
      end
    end
  end

  defp retry_route("import", _stream), do: {:error, :legacy_import_retry_retired}
  defp retry_route("document_extraction", "invoice"), do: {:error, :gl_mutation_replay_retired}
  defp retry_route("document_extraction", _document_type), do: {:error, :unsupported_workflow}

  defp retry_route(_provider, document_type) do
    if gl_document_type?(document_type) do
      {:error, :gl_mutation_replay_retired}
    else
      {:error, :unsupported_workflow}
    end
  end

  defp gl_document_type?(document_type) do
    Enum.any?(GlMutationRegistry.resources(), &(document_type in &1.document_types))
  end

  defp resolve_success(record, success, resolution, opts) do
    actor = Keyword.get(opts, :actor)

    case resolve!(
           record,
           %{
             resolved_by: actor_label(actor),
             resolution: resolution
           },
           opts
         ) do
      {:ok, _record} -> success
      {:error, reason} -> {:error, reason}
    end
  end

  defp parse_workflow_name(workflow_name) when is_binary(workflow_name) do
    case String.split(workflow_name, ".", parts: 2) do
      [provider, document_type] ->
        {:ok, provider, document_type}

      _ ->
        {:error, :invalid_workflow_name}
    end
  end

  defp get_attr(attrs, key) do
    case Map.fetch(attrs, key) do
      {:ok, nil} -> Map.get(attrs, Atom.to_string(key))
      {:ok, value} -> value
      :error -> Map.get(attrs, Atom.to_string(key))
    end
  end

  defp active_status?(status) when status in @active_quarantine_statuses, do: true
  defp active_status?(status) when status in ["open", "investigating"], do: true
  defp active_status?(_status), do: false

  defp payload_hash(nil), do: nil

  defp payload_hash(payload) do
    Hash.compute_hash(payload)
  rescue
    error ->
      Logger.warning("Skipping quarantine dedup hash for unsupported payload: #{inspect(error)}")
      nil
  end

  defp update_record_and_sync_inbox(record, action, attrs, opts, sync_fun) do
    Repo.transaction(fn ->
      Repo.put_tenant(record.tenant_id)

      with {:ok, updated_record} <- update_record(record, action, attrs, opts),
           :ok <- maybe_sync_inbox_task(updated_record, Keyword.get(opts, :actor), opts, sync_fun) do
        {:ok, updated_record}
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> Repo.unwrap_transaction()
  end

  defp maybe_sync_inbox_task(record, actor, opts, sync_fun) do
    if Keyword.get(opts, :sync_inbox_task?, true) do
      sync_fun.(record, actor)
    else
      :ok
    end
  end

  defp update_record(record, action, attrs, opts) do
    actor = Keyword.get(opts, :actor)

    record
    |> Changeset.for_update(action, attrs, changeset_opts(record.tenant_id, actor))
    |> Ash.update(ash_action_opts(record.tenant_id, actor))
  end

  defp record_retry_attempt(record, reason, opts) do
    details = record.details || %{}

    retry_count =
      case Map.get(details, "retry_count") || Map.get(details, :retry_count) do
        count when is_integer(count) -> count + 1
        _ -> 1
      end

    updated_details =
      Map.merge(details, %{
        "retry_count" => retry_count,
        "last_retry_error" =>
          retry_error_message(reason) |> compact_message() |> UserMessage.truncate(200),
        "last_retried_at" => DateTime.utc_now() |> DateTime.to_iso8601()
      })

    update_record(record, :record_retry_attempt, %{details: updated_details}, opts)
  end

  defp changeset_opts(tenant_id, nil), do: [tenant: tenant_id]
  defp changeset_opts(tenant_id, actor), do: [tenant: tenant_id, actor: actor]

  defp read_opts(nil, nil), do: []
  defp read_opts(nil, actor), do: [actor: actor]
  defp read_opts(tenant_id, nil), do: [tenant: tenant_id, authorize?: false]
  defp read_opts(tenant_id, actor), do: [tenant: tenant_id, actor: actor]

  defp query_opts(nil), do: []
  defp query_opts(actor), do: [actor: actor]

  defp read_action_opts(tenant_id, nil), do: [tenant: tenant_id, authorize?: false]
  defp read_action_opts(tenant_id, _actor), do: [tenant: tenant_id]

  defp ash_action_opts(tenant_id, nil), do: [tenant: tenant_id, authorize?: false]
  defp ash_action_opts(tenant_id, _actor), do: [tenant: tenant_id]

  defp inbox_action_opts(tenant_id, nil), do: [tenant: tenant_id, authorize?: false]
  defp inbox_action_opts(tenant_id, actor), do: [tenant: tenant_id, actor: actor]

  defp actor_label(nil), do: "system"

  defp actor_label(%Actor{api_client_name: name}) when is_binary(name) and name != "", do: name
  defp actor_label(%Actor{api_client_id: id}) when is_binary(id) and id != "", do: id

  defp actor_label(%Actor{user: %{email: email}}) when is_binary(email) and email != "",
    do: email

  defp actor_label(%Actor{user: user}) when is_map(user) do
    Map.get(user, :name) || Map.get(user, :first_name) || Map.get(user, :last_name) || "system"
  end

  defp actor_label(_actor), do: "system"

  defp compact_message(message) do
    message
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  defp emit_quarantine_created_telemetry(record) do
    :telemetry.execute(
      [:backfill, :quarantine, :created],
      %{count: 1},
      %{
        record_id: record.id,
        workflow: record.workflow,
        reason: record.reason,
        tenant_id: record.tenant_id,
        status: record.status
      }
    )
  end

  defp emit_quarantine_recurred_telemetry(record) do
    :telemetry.execute(
      [:backfill, :quarantine, :recurred],
      %{count: 1},
      %{
        record_id: record.id,
        workflow: record.workflow,
        reason: record.reason,
        tenant_id: record.tenant_id,
        occurrence_count: record.occurrence_count
      }
    )
  end

  defp resolve_associated_inbox_task(record, actor) do
    case Inbox.get_task_for_source("quarantine_record", record.id, tenant: record.tenant_id) do
      {:ok, nil} ->
        :ok

      {:ok, %{status: :dismissed} = task} ->
        Logger.debug(
          "Skipping dismissed inbox task #{task.id} while resolving quarantine record #{record.id}"
        )

        :ok

      {:ok, task} ->
        case Inbox.resolve_task(
               task,
               inbox_resolution_attrs(record, actor),
               inbox_action_opts(record.tenant_id, actor)
             ) do
          {:ok, _} ->
            Logger.debug("Resolved inbox task #{task.id} for quarantine record #{record.id}")
            :ok

          {:error, reason} ->
            Logger.warning(
              "Failed to resolve inbox task #{task.id} for quarantine #{record.id}: #{inspect(reason)}"
            )

            {:error, reason}
        end

      {:error, reason} ->
        Logger.warning(
          "Failed to find inbox task for quarantine #{record.id}: #{inspect(reason)}"
        )

        {:error, reason}
    end
  end

  defp dismiss_associated_inbox_task(record, actor) do
    case Inbox.get_task_for_source("quarantine_record", record.id, tenant: record.tenant_id) do
      {:ok, nil} ->
        :ok

      {:ok, %{status: :resolved} = task} ->
        Logger.debug(
          "Skipping resolved inbox task #{task.id} while failing quarantine record #{record.id}"
        )

        :ok

      {:ok, task} ->
        case Inbox.dismiss_task(
               task,
               inbox_resolution_attrs(record, actor),
               inbox_action_opts(record.tenant_id, actor)
             ) do
          {:ok, _} ->
            Logger.debug("Dismissed inbox task #{task.id} for quarantine record #{record.id}")
            :ok

          {:error, reason} ->
            Logger.warning(
              "Failed to dismiss inbox task #{task.id} for quarantine #{record.id}: #{inspect(reason)}"
            )

            {:error, reason}
        end

      {:error, reason} ->
        Logger.warning(
          "Failed to find inbox task for quarantine #{record.id}: #{inspect(reason)}"
        )

        {:error, reason}
    end
  end

  defp inbox_resolution_attrs(record, actor) do
    attrs = %{resolved_by_id: Actor.user_id(actor)}

    case record.resolution do
      resolution when is_binary(resolution) and resolution != "" ->
        Map.put(attrs, :resolution_notes, resolution)

      _ ->
        attrs
    end
  end
end
