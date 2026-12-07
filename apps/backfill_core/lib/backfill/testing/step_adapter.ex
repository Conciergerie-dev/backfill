# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.StepAdapter do
  @moduledoc """
  Closed registry of production-path operations available to scenario packs.

  The YAML DSL cannot name arbitrary modules or functions. GL-posting documents
  always enter through their workflow boundary so versioning, policy dispatch,
  posting, and quarantine behavior remain representative of the application.
  """

  import Ecto.Query

  alias Backfill.Documents.Tombstone
  alias Backfill.Domains.Finance
  alias Backfill.Domains.Platform
  alias Backfill.Inbound.Finance.{ExpenseWorkflow, InvoiceWorkflow, JournalEntryWorkflow}
  alias Backfill.Inbound.Finance.{PaymentWorkflow, VendorBillWorkflow}
  alias Backfill.Ledger.PeriodLock
  alias Backfill.Policies.Config
  alias Backfill.Provenance.Codecs.Expense, as: ExpenseCodec
  alias Backfill.Provenance.{Digest, MutationContext, MutationEventContext}
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalMutation, CanonicalVersion, LedgerMutationGroup}
  alias Backfill.Resources.Finance.Expense
  alias Backfill.Tenants
  alias Backfill.Testing.RunContext

  @job_drain_poll_attempts 100
  @job_drain_poll_interval_ms 50

  @type result :: {:ok, term()} | {:error, term()}

  @spec run(String.t(), map(), RunContext.t(), keyword()) :: result()
  def run("expense.record", input, %RunContext{} = context, opts) do
    step_index = Keyword.fetch!(opts, :step_index)
    accepted_at = %{context.clock | microsecond: {elem(context.clock.microsecond, 0), 6}}

    release_digest =
      Application.get_env(:backfill_core, :release_digest) ||
        System.get_env("BACKFILL_RELEASE_DIGEST") || "development"

    mutation_context =
      MutationContext.for_system(context.tenant.id,
        executor_id: "Backfill.Testing.StepAdapter:expense.record",
        executor_version: release_digest,
        executor_digest: release_digest,
        idempotency_scope: "ledgerci-scenario:expense.record",
        idempotency_key: "#{context.run_id}:#{step_index}",
        correlation_id: context.run_id,
        accepted_at: accepted_at
      )

    event_idempotency_key = "#{context.run_id}:#{step_index}:expense"

    event_opts =
      [
        group_ordinal: 1,
        event_idempotency_key: event_idempotency_key,
        accepted_at: accepted_at
      ] ++ expense_expected_base(input, mutation_context, event_idempotency_key)

    mutation_event = MutationEventContext.new!(mutation_context, event_opts)

    ExpenseWorkflow.process(
      context.tenant,
      %{"document_type" => "expense", "payload" => input},
      default_connection?: false,
      mutation_context: mutation_context,
      mutation_event: mutation_event,
      finalize_mutation_group?: true
    )
  end

  def run("expense.record", _input, _context, _opts),
    do: {:error, :scenario_run_context_required}

  def run("journal_entry.expect_closed_period", input, %RunContext{} = context, opts) do
    step_index = Keyword.fetch!(opts, :step_index)
    accepted_at = %{context.clock | microsecond: {elem(context.clock.microsecond, 0), 6}}

    release_digest =
      Application.get_env(:backfill_core, :release_digest) ||
        System.get_env("BACKFILL_RELEASE_DIGEST") || "development"

    mutation_context =
      MutationContext.for_system(context.tenant.id,
        executor_id: "Backfill.Testing.StepAdapter:journal_entry.expect_closed_period",
        executor_version: release_digest,
        executor_digest: release_digest,
        idempotency_scope: "ledgerci-scenario:journal_entry.expect_closed_period",
        idempotency_key: "#{context.run_id}:#{step_index}",
        correlation_id: context.run_id,
        accepted_at: accepted_at
      )

    mutation_event =
      MutationEventContext.new!(mutation_context,
        event_idempotency_scope: "#{mutation_context.idempotency_scope}:manual_journal_entry",
        event_idempotency_key: "#{context.run_id}:#{step_index}:manual-journal-entry",
        group_ordinal: 1,
        accepted_at: accepted_at
      )

    expect_closed_period(input, context, mutation_context, mutation_event)
  end

  def run("journal_entry.expect_closed_period", _input, _context, _opts),
    do: {:error, :scenario_run_context_required}

  def run(adapter, input, context, _opts), do: run(adapter, input, context)

  @spec run(String.t(), map(), RunContext.t()) :: result()
  def run("connection.create", input, context) do
    Platform.create_connection(input, tenant: context.tenant.id, authorize?: false)
  end

  def run("invoice.issue", input, context) do
    InvoiceWorkflow.process(
      context.tenant,
      %{"document_type" => "invoice", "payload" => input},
      default_connection?: false
    )
  end

  def run("vendor_bill.issue", input, context) do
    VendorBillWorkflow.process(context.tenant, input, default_connection?: false)
  end

  def run("payment.record", input, context) do
    PaymentWorkflow.process(context.tenant, input, default_connection?: false)
  end

  def run("document.tombstone", input, context) do
    Tombstone.create_and_reverse(
      Map.fetch!(input, "document_id"),
      Map.fetch!(input, "document_type"),
      context.tenant.id,
      Map.get(input, "reason", "LedgerCI corpus tombstone"),
      scenario_run_context: context
    )
  end

  def run("tenant.complete_onboarding", _input, context) do
    Tenants.update_tenant(context.tenant, %{
      onboarding_step: :complete,
      onboarding_completed_at: context.clock
    })
  end

  def run("exchange_rate.record", input, context) do
    with {:ok, rate_date} <- Date.from_iso8601(input["rate_date"]),
         {:ok, observed_at, _offset} <- DateTime.from_iso8601(input["observed_at"]) do
      input
      |> Map.put("tenant_id", context.tenant.id)
      |> Map.put("rate_date", rate_date)
      |> Map.put("observed_at", observed_at)
      |> Finance.create_exchange_rate(tenant: context.tenant.id, authorize?: false)
    end
  end

  def run("period.close", %{"through" => through}, context) do
    with {:ok, date} <- Date.from_iso8601(through) do
      Tenants.set_closing_date(context.tenant, %{
        books_closed_through: date,
        closing_date_enforcement: :hard_block
      })
    end
  end

  def run("journal_entry.expect_closed_period", _input, _context),
    do: {:error, :scenario_step_index_required}

  def run("jobs.drain", input, %{tenant: %{id: tenant_id}}) do
    queue = input |> Map.get("queue", "policy_dispatch") |> String.to_existing_atom()
    queue_name = Atom.to_string(queue)

    relevant_job_ids =
      Repo.all(
        from(job in Oban.Job,
          where: job.queue == ^queue_name,
          where: fragment("?->>'tenant_id'", job.args) == ^tenant_id,
          where: job.state in ["available", "scheduled", "executing", "retryable"],
          select: job.id
        )
      )

    drain_opts =
      [
        queue: queue,
        with_scheduled: Map.get(input, "with_scheduled", true),
        with_recursion: Map.get(input, "with_recursion", true)
      ]

    drain_to_quiescence(queue_name, tenant_id, drain_opts, @job_drain_poll_attempts)

    result =
      Repo.all(
        from(job in Oban.Job,
          where: job.queue == ^queue_name,
          where: fragment("?->>'tenant_id'", job.args) == ^tenant_id,
          where:
            job.id in ^relevant_job_ids or
              job.state in ["available", "executing", "retryable", "discarded", "cancelled"],
          select: %{state: job.state, errors: job.errors}
        )
      )
      |> summarize_jobs()

    if Enum.any?(~w(cancelled discard failure pending)a, &(Map.fetch!(result, &1) > 0)) do
      {:error, {:oban_drain_failed, result}}
    else
      {:ok, result}
    end
  rescue
    ArgumentError -> {:error, {:unknown_oban_queue, input["queue"]}}
  end

  def run("jobs.drain", _input, _context), do: {:error, :job_drain_requires_tenant}

  def run(adapter, _input, _context), do: {:error, {:unknown_step_adapter, adapter}}

  defp expect_closed_period(input, context, mutation_context, mutation_event) do
    account_map = Config.account_map_for_tenant(context.tenant.id)

    payload = %{
      "source_id" => input["source_id"],
      "entry_number" => input["entry_number"],
      "entry_date" => input["entry_date"],
      "currency" => context.tenant.functional_currency,
      "memo" => "LedgerCI closed-period rejection probe",
      "lines" => [
        %{
          "account_id" => account_map |> Map.fetch!(input["debit_slot"]) |> Map.fetch!(:id),
          "debit_amount" => input["amount"]
        },
        %{
          "account_id" => account_map |> Map.fetch!(input["credit_slot"]) |> Map.fetch!(:id),
          "credit_amount" => input["amount"]
        }
      ]
    }

    case JournalEntryWorkflow.create_system(context.tenant, payload,
           mutation_context: mutation_context,
           mutation_event: mutation_event
         ) do
      {:error, error} ->
        if PeriodLock.period_closed?(error) do
          {:ok,
           %{
             entry_date: input["entry_date"],
             closed_through: Date.to_iso8601(PeriodLock.closed_through(context.tenant.id)),
             reason: PeriodLock.period_closed_reason(error)
           }}
        else
          {:error, error}
        end

      {:ok, entry} ->
        {:error, {:expected_closed_period_rejection, entry.id}}
    end
  end

  defp expense_expected_base(input, mutation_context, event_idempotency_key) do
    group_attrs = MutationContext.to_group_attributes(mutation_context)

    {event_scope, event_key_hash} =
      Digest.idempotency(
        "#{mutation_context.idempotency_scope}:expense",
        event_idempotency_key
      )

    existing_mutation =
      Repo.one(
        from(mutation in CanonicalMutation,
          join: group in LedgerMutationGroup,
          on:
            group.tenant_id == mutation.tenant_id and
              group.id == mutation.mutation_group_id,
          where:
            mutation.tenant_id == ^mutation_context.tenant_id and
              mutation.document_type == "finance.expense" and
              group.idempotency_scope == ^group_attrs.idempotency_scope and
              group.idempotency_key_hash == ^group_attrs.idempotency_key_hash and
              mutation.event_idempotency_scope == ^event_scope and
              mutation.event_idempotency_key_hash == ^event_key_hash
        )
      )

    case existing_mutation do
      %CanonicalMutation{} = mutation ->
        expected_base_options(
          mutation.expected_base_version_id,
          mutation.expected_base_content_hash
        )

      nil ->
        current_expense_base(input, mutation_context.tenant_id)
    end
  end

  defp current_expense_base(input, tenant_id) do
    case input["source_id"] || input["expense_id"] do
      nil ->
        []

      source_id ->
        input
        |> current_expense_base_query(tenant_id, source_id)
        |> Repo.one()
        |> expected_base_options()
    end
  end

  defp current_expense_base_query(input, tenant_id, source_id) do
    source_system = input["source_system"] || "api"

    query =
      from(expense in Expense,
        join: version in CanonicalVersion,
        on:
          version.tenant_id == expense.tenant_id and
            version.document_id == expense.id,
        where:
          expense.tenant_id == ^tenant_id and
            expense.source_system == ^source_system and
            expense.source_id == ^source_id and
            version.document_type == "finance.expense" and
            version.latest == true,
        select: version
      )

    case input["connection_id"] do
      nil -> where(query, [expense], is_nil(expense.connection_id))
      connection_id -> where(query, [expense], expense.connection_id == ^connection_id)
    end
  end

  defp expected_base_options(%CanonicalVersion{} = version) do
    expected_base_options(version.id, ExpenseCodec.content_hash(version))
  end

  defp expected_base_options(nil), do: []

  defp expected_base_options(nil, nil), do: []

  defp expected_base_options(version_id, content_hash) do
    [expected_base_version_id: version_id, expected_base_content_hash: content_hash]
  end

  defp drain_to_quiescence(_queue_name, _tenant_id, _drain_opts, 0), do: :timeout

  defp drain_to_quiescence(queue_name, tenant_id, drain_opts, attempts) do
    Oban.drain_queue(drain_opts)

    runnable_states =
      ["available", "executing"]
      |> then(fn states ->
        if drain_opts[:with_recursion], do: ["retryable" | states], else: states
      end)
      |> then(fn states ->
        if drain_opts[:with_scheduled], do: ["scheduled" | states], else: states
      end)

    if runnable_jobs?(queue_name, tenant_id, runnable_states) do
      Process.sleep(@job_drain_poll_interval_ms)
      drain_to_quiescence(queue_name, tenant_id, drain_opts, attempts - 1)
    else
      confirm_quiescence(queue_name, tenant_id, drain_opts, runnable_states, attempts)
    end
  end

  defp confirm_quiescence(queue_name, tenant_id, drain_opts, runnable_states, attempts) do
    Process.sleep(@job_drain_poll_interval_ms)

    if runnable_jobs?(queue_name, tenant_id, runnable_states) do
      drain_to_quiescence(queue_name, tenant_id, drain_opts, attempts - 1)
    else
      :ok
    end
  end

  defp runnable_jobs?(queue_name, tenant_id, runnable_states) do
    Repo.exists?(
      from(job in Oban.Job,
        where: job.queue == ^queue_name,
        where: fragment("?->>'tenant_id'", job.args) == ^tenant_id,
        where: job.state in ^runnable_states
      )
    )
  end

  defp summarize_jobs(jobs) do
    Enum.reduce(
      jobs,
      %{
        cancelled: 0,
        discard: 0,
        failure: 0,
        pending: 0,
        snoozed: 0,
        success: 0,
        transient_failures: 0
      },
      fn job, counts ->
        key =
          case job.state do
            "cancelled" -> :cancelled
            "completed" -> :success
            "discarded" -> :discard
            "retryable" -> :failure
            "scheduled" -> :snoozed
            _active -> :pending
          end

        counts
        |> Map.update!(key, &(&1 + 1))
        |> Map.update!(:transient_failures, &(&1 + length(job.errors || [])))
      end
    )
  end
end
