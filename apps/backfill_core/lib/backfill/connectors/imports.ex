# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Imports do
  @moduledoc """
  Host entry point for registered native bank import connectors.

  Native imports use ordinary TenantConnection and ImportJob records. No executable
  extension/version rows are created. Each page's records, progress and checkpoint
  commit together after the host rechecks connection and running-job authority.
  Web callers must supply their actor; trusted operator/background calls may omit it.
  """

  import Ecto.Query

  alias Ash.Resource.Info
  alias Backfill.Checks.HasPermission

  alias Backfill.Connectors.{
    Context,
    Error,
    ExecutionLease,
    HTTP,
    Item,
    Page,
    PreparedStream,
    Registry,
    Schedules
  }

  alias Backfill.Domains.{Banking, Import}
  alias Backfill.Imports, as: ImportJobs
  alias Backfill.Platform.{ConnectorCanonicalIngest, ConnectorSync}
  alias Backfill.Repo
  alias Backfill.Resources.Finance.{BankAccount, BankTransaction}
  alias Backfill.Resources.{ImportJob, TenantConnection}

  @timeout_ms 120_000
  @max_pages 100
  @max_records 1000

  def enqueue(tenant_id, connection_id, stream, opts \\ []) do
    with {:ok, connection, registration} <- load(tenant_id, connection_id, opts),
         {:ok, definition} <- stream_definition(connection, registration, stream) do
      config = config_for(connection, registration, definition)

      ImportJobs.create_manual_import(
        tenant_id,
        connection.connector,
        connection.connection_id,
        stream,
        opts |> Keyword.take([:actor, :start]) |> Keyword.put(:config, config)
      )
    end
  end

  @doc "Pins a host-created import to its connection settings and compiled package."
  def config_for(connection, registration, definition) do
    %{
      "source" => "native_connector",
      "nativeConnectionId" => connection.id,
      "nativeImplementation" => registration.identity,
      "nativeConnectionDigest" => connection_digest(connection),
      "nativeCursorVersion" => definition.cursor_version,
      "provider" => registration.descriptor.provider
    }
  end

  @doc "Checks persisted connection and stream authority before admitting a job."
  def runnable(job) do
    with true <- job.config["source"] == "native_connector",
         {:ok, connection, registration} <-
           load_registration(job.tenant_id, job.config["nativeConnectionId"], []),
         true <-
           connection.connector == job.connector and connection.connection_id == job.connection_id,
         {:ok, definition} <- stream_definition(connection, registration, job.stream),
         true <- job.config == config_for(connection, registration, definition) do
      {:ok, connection}
    else
      _invalid -> {:error, :connection_or_implementation_changed}
    end
  end

  def test_connection(tenant_id, connection_id, opts \\ []) do
    with {:ok, connection, registration} <- load(tenant_id, connection_id, opts) do
      context = context(connection, Ecto.UUID.generate(), registration, opts)
      result = invoke(context, fn -> registration.module.test_connection(context) end)

      with {:ok, result} <- result,
           true <- is_map(result) and bounded_json?(result, 16_384) do
        {:ok, %{"status" => "connected"}}
      else
        {:error, %Error{} = reason} -> {:error, reason}
        _invalid -> {:error, error(:invalid_payload)}
      end
    end
  end

  @doc """
  The attachments of one imported transaction, for a connector that exposes
  `attachments/2` (Qonto). Same authentication, origins and deadline as an import page.
  """
  def attachments(tenant_id, connection_id, source_id, opts \\ []) do
    with {:ok, connection, registration} <- load(tenant_id, connection_id, opts),
         {:module, module} <- Code.ensure_loaded(registration.module),
         true <- function_exported?(module, :attachments, 2) do
      context = context(connection, Ecto.UUID.generate(), registration, opts)
      context |> invoke(fn -> module.attachments(context, source_id) end) |> attachment_list()
    else
      {:error, _reason} = failure -> failure
      _unsupported -> {:error, error(:unsupported)}
    end
  end

  defp attachment_list({:ok, attachments}) when is_list(attachments), do: {:ok, attachments}
  defp attachment_list({:error, %Error{} = reason}), do: {:error, reason}
  defp attachment_list(_invalid), do: {:error, error(:invalid_payload)}

  def discover_options(tenant_id, connection_id, setting, query, opts \\ []) do
    with {:ok, connection, registration} <- load(tenant_id, connection_id, opts),
         true <- :discover_options in registration.descriptor.capabilities,
         true <-
           Map.has_key?(registration.descriptor.settings_schema["properties"] || %{}, setting),
         true <- is_map(query) and bounded_json?(query, 4096) do
      context = context(connection, Ecto.UUID.generate(), registration, opts)

      result =
        invoke(context, fn -> registration.module.discover_options(context, setting, query) end)

      case result do
        {:ok, options} -> normalize_options(options)
        {:error, %Error{} = reason} -> {:error, reason}
        _invalid -> {:error, error(:invalid_payload)}
      end
    else
      false -> {:error, error(:unsupported)}
      {:error, _reason} = failure -> failure
    end
  end

  def run_import(job, tenant, opts \\ [])

  def run_import(%ImportJob{config: %{"source" => "native_connector"}} = job, tenant, opts) do
    case execute_import(job, tenant, opts) do
      {:ok, _completed} = success -> success
      {:error, reason} -> fail(job, reason)
    end
  end

  def run_import(_job, _tenant, _opts), do: {:error, error(:invalid_config)}

  defp execute_import(job, tenant, opts) do
    with true <- tenant.id == job.tenant_id,
         {:ok, job} <- ExecutionLease.renew(job),
         {:ok, connection, registration} <-
           load(job.tenant_id, job.config["nativeConnectionId"], []),
         :ok <- authenticate(job, connection, registration),
         {:ok, definition} <- stream_definition(connection, registration, job.stream),
         context <- context(connection, job.id, registration, opts),
         {:ok, %PreparedStream{} = prepared} <-
           invoke(context, fn -> registration.module.prepare_stream(context, definition) end),
         :ok <- validate_preparation(prepared),
         runtime <- runtime(connection, registration),
         {:ok, checkpoint} <-
           ConnectorSync.get_checkpoint(runtime, job.stream, %{partition: prepared.partition}) do
      import_pages(job, registration, context, prepared, checkpoint, 0)
    else
      {:error, %Error{} = reason} -> {:error, reason}
      _invalid -> {:error, error(:invalid_config)}
    end
  rescue
    _exception -> {:error, error(:transient)}
  end

  defp load(tenant_id, connection_id, opts) do
    with {:ok, connection, registration} <- load_registration(tenant_id, connection_id, opts),
         :ok <-
           invoke(
             %{
               tenant_id: connection.tenant_id,
               deadline: System.monotonic_time(:millisecond) + 5000
             },
             fn -> Registry.validate_settings(registration, settings(connection)) end
           ) do
      {:ok, connection, registration}
    else
      {:error, _reason} = failure -> failure
      _invalid -> {:error, error(:invalid_config)}
    end
  end

  # Admission runs while the scheduler owns its transaction and locks. Package
  # callbacks run separately during setup and execution, outside those locks.
  defp load_registration(tenant_id, connection_id, opts) do
    authorized? =
      not Keyword.has_key?(opts, :actor) or
        HasPermission.match?(opts[:actor], nil, permission: "connectors:write")

    ash_opts =
      if Keyword.has_key?(opts, :actor),
        do: [tenant: tenant_id, actor: opts[:actor]],
        else: [tenant: tenant_id, authorize?: false]

    with true <- authorized?,
         {:ok, %TenantConnection{enabled: true} = connection} <-
           Ash.get(TenantConnection, connection_id, ash_opts),
         {:ok, registrations} <- Registry.configured(),
         {:ok, registration} <- Registry.fetch(registrations, connection.connector) do
      {:ok, connection, registration}
    else
      false -> {:error, error(:auth)}
      _invalid -> {:error, error(:invalid_config)}
    end
  end

  defp context(connection, run_id, registration, opts) do
    deadline = System.monotonic_time(:millisecond) + @timeout_ms

    %Context{
      tenant_id: connection.tenant_id,
      connection_id: connection.connection_id,
      run_id: run_id,
      settings: settings(connection),
      deadline: deadline,
      http:
        HTTP.bind(
          connection,
          registration.descriptor,
          deadline,
          Keyword.get(opts, :http, [])
        )
    }
  end

  defp settings(connection), do: Map.get(connection.config, "settings", %{})

  defp stream_definition(connection, registration, stream) do
    case Enum.find(registration.descriptor.streams, &(&1.key == stream)) do
      nil ->
        {:error, error(:unsupported)}

      definition ->
        enabled = get_in(connection.sync_settings, [stream, "enabled"])

        if enabled == true or (is_nil(enabled) and definition.default_enabled?) do
          {:ok, definition}
        else
          {:error, error(:invalid_config)}
        end
    end
  end

  defp authenticate(job, connection, registration) do
    valid =
      job.status == :running and job.connector == connection.connector and
        job.connection_id == connection.connection_id and
        job.config["nativeImplementation"] == registration.identity and
        job.config["nativeConnectionDigest"] == connection_digest(connection)

    if valid, do: :ok, else: {:error, error(:invalid_config)}
  end

  defp connection_digest(connection) do
    {connection.id, connection.connector, connection.connection_id, connection.secret_ref,
     connection.config, connection.sync_settings, connection.enabled}
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  defp validate_preparation(%PreparedStream{partition: partition, context: context})
       when (is_map(partition) or is_nil(partition)) and is_map(context) do
    if json?(partition) and json?(context), do: :ok, else: {:error, error(:invalid_payload)}
  end

  defp validate_preparation(_prepared), do: {:error, error(:invalid_payload)}

  defp import_pages(_job, _registration, _context, _prepared, _checkpoint, @max_pages),
    do: {:error, error(:timeout)}

  defp import_pages(job, registration, context, prepared, checkpoint, page_number) do
    definition = Enum.find(registration.descriptor.streams, &(&1.key == job.stream))

    with {:ok, job} <- ExecutionLease.renew(job),
         {:ok, {page, outcomes}} <-
           invoke(context, fn ->
             fetch_page(registration, context, definition, prepared, checkpoint)
           end),
         {:ok, updated} <- commit_page(job, registration, prepared, checkpoint, page, outcomes) do
      if page.done? do
        {:ok, updated}
      else
        import_pages(
          updated,
          registration,
          context,
          prepared,
          page.next_checkpoint,
          page_number + 1
        )
      end
    end
  end

  defp fetch_page(registration, context, definition, prepared, checkpoint) do
    with {:ok, %Page{} = page} <-
           registration.module.fetch_page(context, definition, prepared, checkpoint),
         :ok <- validate_page(page, checkpoint),
         {:ok, outcomes} <- normalize(page, registration, context, prepared) do
      {:ok, {page, outcomes}}
    else
      {:error, %Error{} = reason} -> {:error, reason}
      _invalid -> {:error, error(:invalid_payload)}
    end
  end

  defp validate_page(%Page{next_checkpoint: nil}, checkpoint) when not is_nil(checkpoint),
    do: {:error, error(:invalid_payload)}

  defp validate_page(
         %Page{records: records, context: %{} = context, done?: done} = page,
         checkpoint
       )
       when is_list(records) and is_boolean(done) do
    valid =
      length(records) <= @max_records and Enum.all?(records, &is_map/1) and json?(records) and
        json?(page.next_checkpoint) and json?(context) and
        (done or page.next_checkpoint != checkpoint)

    if valid, do: :ok, else: {:error, error(:invalid_payload)}
  end

  defp validate_page(_page, _checkpoint), do: {:error, error(:invalid_payload)}

  defp normalize(page, registration, context, prepared) do
    mapping = Map.merge(prepared.context, page.context)

    Enum.reduce_while(page.records, {:ok, []}, fn record, {:ok, outcomes} ->
      case normalize_result(registration.module.normalize(record, context.settings, mapping)) do
        {:ok, items} -> {:cont, {:ok, outcomes ++ items}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp normalize_result({:ok, items}) when is_list(items) and length(items) in 1..20,
    do: {:ok, items}

  defp normalize_result({:skip, reason}) when is_binary(reason) do
    if Regex.match?(~r/\A[a-z][a-z0-9_]{0,63}\z/, reason),
      do: {:ok, [{:skip, reason}]},
      else: {:error, error(:invalid_payload)}
  end

  defp normalize_result({:skip, reason, evidence}) when is_binary(reason) and is_map(evidence) do
    if Regex.match?(~r/\A[a-z][a-z0-9_]{0,63}\z/, reason) and bounded_json?(evidence, 16_384),
      do: {:ok, [{:skip, reason, evidence}]},
      else: {:error, error(:invalid_payload)}
  end

  defp normalize_result({:error, %Error{} = reason}), do: {:error, reason}
  defp normalize_result(_result), do: {:error, error(:invalid_payload)}

  defp commit_page(job, registration, prepared, checkpoint, page, outcomes) do
    Repo.transaction(fn ->
      Repo.put_tenant(job.tenant_id)
      Repo.advisory_xact_lock(job.tenant_id, "#{job.connector}:#{job.connection_id}")

      current_job =
        ImportJob
        |> where([j], j.id == ^job.id and j.tenant_id == ^job.tenant_id)
        |> lock("FOR UPDATE")
        |> Repo.one()

      connection =
        TenantConnection
        |> where([c], c.id == ^job.config["nativeConnectionId"] and c.tenant_id == ^job.tenant_id)
        |> lock("FOR UPDATE")
        |> Repo.one()

      with %ImportJob{} <- current_job,
           %TenantConnection{enabled: true} <- connection,
           true <- ExecutionLease.current?(current_job, job),
           :ok <- authenticate(current_job, connection, registration),
           {:ok, _definition} <- stream_definition(connection, registration, job.stream),
           runtime <- runtime(connection, registration),
           {:ok, ^checkpoint} <-
             ConnectorSync.get_checkpoint(runtime, job.stream, %{partition: prepared.partition}),
           :ok <- lock_source_accounts(outcomes, connection, registration.descriptor),
           {:ok, results} <- persist(outcomes, connection, registration, job),
           {:ok, _checkpoint} <-
             ConnectorSync.set_checkpoint(runtime, job.stream, page.next_checkpoint, %{
               partition: prepared.partition
             }),
           {:ok, progressed} <- progress(current_job, page, results, prepared),
           {:ok, updated} <- finish_page(progressed, page.done?, connection) do
        updated
      else
        _failed -> Repo.rollback(error(:invalid_payload))
      end
    end)
  end

  # Different connections share the bank account source identity. Lock every source
  # in a stable order before ownership checks so competing first imports cannot
  # claim each other's accounts; dependency references use the same lock.
  defp lock_source_accounts(outcomes, connection, descriptor) do
    outcomes
    |> Enum.flat_map(fn
      %Item{document_type: "bank_account", source_id: id} when is_binary(id) -> [id]
      %Item{references: %{"bank_account_id" => {"bank_account", id}}} when is_binary(id) -> [id]
      _outcome -> []
    end)
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.each(fn id ->
      Repo.advisory_xact_lock(
        connection.tenant_id,
        "native:#{descriptor.provider}:bank_account:#{id}"
      )
    end)

    :ok
  end

  defp persist(outcomes, connection, registration, job) do
    Enum.reduce_while(outcomes, {:ok, []}, fn
      {:skip, reason}, {:ok, results} ->
        {:cont, {:ok, results ++ [%{"status" => "skipped", "reason" => reason}]}}

      {:skip, reason, evidence}, {:ok, results} ->
        outcome = %{"status" => "skipped", "reason" => reason, "sourceEvidence" => evidence}
        {:cont, {:ok, results ++ [outcome]}}

      %Item{} = item, {:ok, results} ->
        case persist_item(item, connection, registration, job) do
          {:ok, result} ->
            {:cont, {:ok, results ++ [Map.put(result, "sourceId", item.source_id)]}}

          _invalid ->
            {:halt, {:error, error(:invalid_payload)}}
        end

      _invalid, _results ->
        {:halt, {:error, error(:invalid_payload)}}
    end)
  end

  defp persist_item(item, connection, registration, job) do
    with :ok <- validate_item(item, registration),
         {:ok, payload} <- resolve_references(item, connection, registration.descriptor) do
      ingest_item(item, payload, connection, registration, job)
    else
      {:duplicate, existing} ->
        {:ok, observation_outcome(item, existing, "duplicate")}

      {:observation, existing, balances} ->
        with {:ok, observed} <-
               Banking.observe_bank_balance(existing, balances,
                 tenant: connection.tenant_id,
                 authorize?: false
               ) do
          {:ok, observation_outcome(item, observed, "ingested")}
        end

      {:error, _reason} = failure ->
        failure
    end
  end

  defp observation_outcome(item, record, status) do
    %{
      "status" => status,
      "documentType" => item.document_type,
      "documentId" => record.id,
      "sourceEvidence" => item.evidence,
      "sourceMetadata" => Map.get(item.payload, "metadata", %{})
    }
  end

  defp ingest_item(item, payload, connection, registration, job) do
    payload =
      payload
      |> Map.put("source_id", item.source_id)
      |> Map.update(
        "metadata",
        %{"nativeEvidence" => item.evidence},
        &Map.put(&1, "nativeEvidence", item.evidence)
      )

    ConnectorCanonicalIngest.ingest_native_bank(
      connection,
      registration.descriptor,
      registration.identity,
      job.stream,
      item.document_type,
      payload,
      job.id
    )
  end

  defp validate_item(item, registration) do
    valid =
      item.document_type in registration.descriptor.canonical_types and
        is_binary(item.source_id) and byte_size(item.source_id) in 1..512 and
        valid_payload?(item.payload, item.document_type) and
        is_map(item.references) and is_map(item.evidence) and json?(item.evidence)

    if valid, do: :ok, else: {:error, error(:invalid_payload)}
  end

  defp valid_payload?(payload, document_type) when is_map(payload) do
    forbidden =
      ~w(gl_account_id gl_account_code expense_account_code revenue_account_code transfer_account_code expense_account_id revenue_account_id transfer_account_id default_expense_account_id default_income_account_id)

    forbidden =
      if document_type == "bank_transaction", do: ["status" | forbidden], else: forbidden

    json?(payload) and is_map(Map.get(payload, "metadata", %{})) and
      not Enum.any?(forbidden, &Map.has_key?(payload, &1)) and
      Enum.all?(~w(amount running_balance current_balance available_balance), fn field ->
        value = payload[field]
        is_nil(value) or is_integer(value) or is_binary(value)
      end)
  end

  defp valid_payload?(_payload, _document_type), do: false

  defp resolve_references(
         %Item{document_type: "bank_account", references: refs} = item,
         connection,
         descriptor
       )
       when map_size(refs) == 0 do
    case BankAccount
         |> where(
           [a],
           a.tenant_id == ^connection.tenant_id and
             a.source_system == ^descriptor.provider and a.source_id == ^item.source_id
         )
         |> lock("FOR UPDATE")
         |> Repo.one() do
      nil ->
        {:ok, preserve_host_metadata(item.payload, %{})}

      %BankAccount{metadata: metadata} = existing ->
        if get_in(metadata, ["backfill", "provenance", "canonicalConnectionId"]) == connection.id,
          do: account_payload(item.payload, existing),
          else: {:error, error(:invalid_payload)}
    end
  end

  defp resolve_references(
         %Item{
           document_type: "bank_transaction",
           references: %{"bank_account_id" => {"bank_account", source_id}} = refs
         } = item,
         connection,
         descriptor
       )
       when map_size(refs) == 1 and is_binary(source_id) do
    account_query =
      where(
        BankAccount,
        [a],
        a.tenant_id == ^connection.tenant_id and
          a.source_system == ^descriptor.provider and a.source_id == ^source_id
      )

    with %BankAccount{id: id, metadata: metadata} <- Repo.one(lock(account_query, "FOR UPDATE")),
         true <-
           get_in(metadata, ["backfill", "provenance", "canonicalConnectionId"]) == connection.id do
      transaction_payload(item, connection, descriptor, id)
    else
      _invalid -> {:error, error(:invalid_payload)}
    end
  end

  defp resolve_references(_item, _connection, _descriptor), do: {:error, error(:invalid_payload)}

  defp account_payload(payload, existing) do
    identity_fields = ~w(institution_id mask account_type currency import_start_date)a

    # A bank may rename or close an account, and an admin may rename it here: once
    # transactions are posted, the stored label and status stay and only the balance moves.
    label_fields = ~w(institution_name name status)a
    balance_fields = ~w(current_balance available_balance balance_as_of)a
    same? = fn fields -> Enum.all?(fields, &same_account_field?(payload, existing, &1)) end

    same_identity? =
      same?.(identity_fields) and (same?.(label_fields) or protected_account?(existing))

    cond do
      same_identity? and same?.(balance_fields) ->
        {:duplicate, existing}

      same_identity? ->
        if Map.has_key?(payload, "balance_as_of"),
          do: {:observation, existing, Map.take(payload, Enum.map(balance_fields, &to_string/1))},
          else: {:error, error(:invalid_payload)}

      protected_account?(existing) ->
        {:error, error(:invalid_payload)}

      true ->
        {:ok, preserve_host_metadata(payload, existing.metadata)}
    end
  end

  defp same_account_field?(payload, existing, field) do
    case Map.fetch(payload, Atom.to_string(field)) do
      :error ->
        true

      {:ok, value} ->
        attribute = Info.attribute(BankAccount, field)

        value =
          if field == :currency and is_binary(value),
            do: value |> String.trim() |> String.upcase(),
            else: value

        case Ash.Type.cast_input(attribute.type, value, attribute.constraints) do
          {:ok, cast} ->
            Ash.Type.equal?(attribute.type, cast, Map.get(existing, field), attribute.constraints)

          _invalid ->
            false
        end
    end
  end

  defp protected_account?(account) do
    markers = ~w(bank_mutation_attempt_id bank_unpost_attempt_id bank_successor_attempt_id)

    BankTransaction
    |> where([t], t.tenant_id == ^account.tenant_id and t.bank_account_id == ^account.id)
    |> where(
      [t],
      t.status in [:posted, :reconciled] or
        fragment("jsonb_exists_any(?, ?)", t.metadata, ^markers)
    )
    |> select(true)
    |> limit(1)
    |> Repo.one()
    |> Kernel.==(true)
  end

  defp transaction_payload(item, connection, descriptor, bank_account_id) do
    existing =
      BankTransaction
      |> where(
        [t],
        t.tenant_id == ^connection.tenant_id and t.bank_account_id == ^bank_account_id and
          t.source_system == ^descriptor.provider and t.source_id == ^item.source_id
      )
      |> lock("FOR UPDATE")
      |> Repo.one()

    case preserve_posted_values(item.payload, existing) do
      {:ok, payload} ->
        payload = preserve_host_metadata(payload, (existing && existing.metadata) || %{})
        {:ok, Map.put(payload, "bank_account_id", bank_account_id)}

      result ->
        result
    end
  end

  defp preserve_host_metadata(payload, existing) do
    metadata = Map.put(existing || %{}, "nativeMetadata", Map.get(payload, "metadata", %{}))
    Map.put(payload, "metadata", metadata)
  end

  # Authenticated heads include timestamps and all metadata. Even a metadata-only
  # upsert would invalidate later reconciliation or unpost authority.
  defp preserve_posted_values(payload, %BankTransaction{} = existing) do
    markers = ~w(bank_mutation_attempt_id bank_unpost_attempt_id bank_successor_attempt_id)

    accounts = [
      existing.expense_account_id,
      existing.revenue_account_id,
      existing.transfer_account_id
    ]

    cond do
      existing.status in [:posted, :reconciled] or
          Enum.any?(markers, &Map.has_key?(existing.metadata || %{}, &1)) ->
        duplicate_protected_transaction(payload, existing)

      Enum.any?(accounts, &(not is_nil(&1))) ->
        {:ok,
         Map.merge(payload, %{
           "category" => existing.category,
           "transaction_type" => existing.transaction_type
         })}

      true ->
        {:ok, payload}
    end
  end

  defp preserve_posted_values(payload, _existing), do: {:ok, payload}

  defp duplicate_protected_transaction(payload, existing) do
    with {:ok, %Decimal{} = amount} <- Ecto.Type.cast(:decimal, payload["amount"]),
         {:ok, %DateTime{} = posted_at} <-
           Ecto.Type.cast(:utc_datetime_usec, payload["posted_at"]),
         true <- Decimal.equal?(amount, existing.amount),
         true <- is_binary(payload["currency"]),
         true <- String.upcase(payload["currency"]) == existing.currency,
         :eq <- DateTime.compare(posted_at, existing.posted_at) do
      {:duplicate, existing}
    else
      _changed -> {:error, error(:invalid_payload)}
    end
  end

  defp progress(job, page, results, prepared) do
    snapshot = Map.update(job.config_snapshot, "nativePages", [], & &1)

    pages =
      snapshot["nativePages"] ++
        [
          %{
            "partition" => prepared.partition,
            "checkpoint" => page.next_checkpoint,
            "outcomes" => results
          }
        ]

    imported = Enum.count(results, &(&1["status"] == "ingested"))

    Import.record_import_progress(
      job,
      %{
        imported: imported,
        skipped: length(results) - imported,
        config_snapshot: Map.put(snapshot, "nativePages", pages)
      },
      tenant: job.tenant_id,
      authorize?: false
    )
  end

  defp finish_page(job, true, connection) do
    with {:ok, completed} <-
           Import.complete_import_job(job, tenant: job.tenant_id, authorize?: false),
         {:ok, _count} <-
           if(job.job_type == :scheduled,
             do: Schedules.reconcile(connection),
             else: {:ok, 0}
           ) do
      {:ok, completed}
    end
  end

  defp finish_page(job, false, _connection), do: {:ok, job}

  defp runtime(connection, registration),
    do: %{
      native_connection: connection,
      descriptor: registration.descriptor,
      identity: registration.identity
    }

  defp invoke(context, fun) do
    remaining = max(context.deadline - System.monotonic_time(:millisecond), 0)

    if remaining == 0 do
      {:error, error(:timeout)}
    else
      task =
        Task.Supervisor.async_nolink(Backfill.Platform.TaskSupervisor, fn ->
          invoke_callback(fun)
        end)

      case Task.yield(task, remaining) || Task.shutdown(task, :brutal_kill) do
        {:ok, result} -> result
        _timeout -> {:error, error(:timeout)}
      end
    end
  end

  defp invoke_callback(fun) do
    case fun.() do
      {:error, %Error{} = reason} -> {:error, sanitize_error(reason)}
      {:error, _reason} -> {:error, error(:invalid_payload)}
      result -> result
    end
  catch
    _kind, _reason -> {:error, error(:invalid_payload)}
  end

  defp fail(job, reason) do
    safe = sanitize_error(reason)

    result =
      Repo.transaction(fn ->
        Repo.put_tenant(job.tenant_id)

        current =
          ImportJob
          |> where([j], j.id == ^job.id and j.tenant_id == ^job.tenant_id)
          |> lock("FOR UPDATE")
          |> Repo.one()

        with %ImportJob{status: :running} <- current,
             true <- ExecutionLease.current?(current, job),
             {:ok, failed} <-
               Import.fail_import_job(
                 current,
                 %{
                   last_error: safe.message,
                   error_details: %{
                     "kind" => to_string(safe.kind),
                     "retryAfterMs" => safe.retry_after_ms
                   }
                 },
                 tenant: job.tenant_id,
                 authorize?: false
               ) do
          failed
        else
          _stale -> Repo.rollback(safe)
        end
      end)

    case result do
      {:ok, failed} ->
        {:error,
         %{
           message: safe.message,
           retryable: safe.kind in [:throttled, :transient, :timeout],
           retry_after_ms: safe.retry_after_ms
         }, failed}

      {:error, _reason} ->
        {:error, safe}
    end
  end

  defp error(kind)
       when kind in [
              :auth,
              :throttled,
              :transient,
              :invalid_payload,
              :invalid_config,
              :unsupported,
              :timeout
            ],
       do: %Error{
         kind: kind,
         message: "Native connector #{kind}; inspect configuration or sanitized provider fixtures"
       }

  defp error(_kind), do: error(:invalid_payload)

  defp sanitize_error(%Error{kind: kind, retry_after_ms: retry_after}) do
    safe = error(kind)

    if safe.kind == :throttled and is_integer(retry_after) and retry_after >= 0,
      do: %{safe | retry_after_ms: min(retry_after, 3_600_000)},
      else: safe
  end

  defp sanitize_error(_reason), do: error(:invalid_payload)

  defp normalize_options(options) when is_list(options) and length(options) <= 100 do
    if Enum.all?(options, &valid_option?/1),
      do: {:ok, Enum.map(options, &Map.take(&1, [:id, :label]))},
      else: {:error, error(:invalid_payload)}
  end

  defp normalize_options(_options), do: {:error, error(:invalid_payload)}

  defp valid_option?(%{id: id, label: label})
       when is_binary(id) and byte_size(id) in 1..512 and is_binary(label) and
              byte_size(label) in 1..512,
       do: String.valid?(id) and String.valid?(label)

  defp valid_option?(_option), do: false

  defp bounded_json?(value, bytes), do: json?(value) and byte_size(Jason.encode!(value)) <= bytes

  defp json?(value) when is_struct(value), do: false

  defp json?(value) when is_map(value),
    do:
      Enum.all?(value, fn {key, nested} ->
        is_binary(key) and String.valid?(key) and json?(nested)
      end)

  defp json?(value) when is_list(value), do: Enum.all?(value, &json?/1)
  defp json?(value) when is_binary(value), do: String.valid?(value)
  defp json?(value), do: is_number(value) or value in [nil, true, false]
end
