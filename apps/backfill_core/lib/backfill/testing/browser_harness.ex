# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.BrowserHarness do
  @moduledoc "Provisions and cleans up production-path companies for full browser journeys."

  import Ecto.Query

  alias Backfill.Accounts
  alias Backfill.Accounts.User
  alias Backfill.Domains.{Banking, Inbox, Ledger, Platform}
  alias Backfill.Platform.ConnectionDefaults
  alias Backfill.Quarantine
  alias Backfill.Repo
  alias Backfill.Resources.Inbox.Task, as: InboxTask
  alias Backfill.Resources.QuarantineRecord
  alias Backfill.TenantContext
  alias Backfill.Tenants
  alias Backfill.Testing.{Company, Environment, Runner, StepAdapter}

  @spec prepare(keyword()) :: {:ok, map()} | {:error, term()}
  def prepare(opts \\ []) do
    Environment.ensure_allowed!()
    output_dir = Keyword.fetch!(opts, :evidence_dir)
    email = "browser-#{Ecto.UUID.generate()}@example.test"

    with {:ok, company} <-
           Company.create("service_company_usd", evidence_dir: Path.join(output_dir, "scenario")),
         tenant = company.context.tenant,
         {:ok, user} <-
           Accounts.create_user(%{email: email, name: "Browser Reviewer"}),
         {:ok, _membership} <-
           Platform.create_tenant_user(
             %{
               user_id: user.id,
               tenant_id: tenant.id,
               role: :admin
             },
             tenant: tenant.id,
             authorize?: false
           ),
         {:ok, bank_journey} <- provision_bank_journey(tenant),
         {:ok, quarantine_journey} <- provision_quarantine_journey(tenant) do
      manifest =
        %{
          "schemaVersion" => 1,
          "baseUrl" => System.get_env("BACKFILL_APP_URL") || "http://localhost:4002",
          "userId" => user.id,
          "tenantId" => tenant.id,
          "tenantSlug" => tenant.slug,
          "invoiceId" => company.context.aliases["june_invoice"].document_id,
          "expenseId" => company.context.aliases["june_expense"].document_id,
          "bankAccountId" => bank_journey.account.id,
          "bankTransactionId" => bank_journey.transaction.id,
          "expenseAccountName" => bank_journey.expense_account.name,
          "quarantinePayload" => quarantine_journey.record.payload,
          "scenarioId" => company.context.scenario.id,
          "scenarioHash" => company.context.scenario.hash,
          "scenarioEvidence" => company.paths
        }
        |> Map.merge(
          retained_quarantine_authority(quarantine_journey.record, quarantine_journey.task)
        )

      {:ok, manifest}
    end
  end

  @spec verify(map(), Path.t()) :: {:ok, map()} | {:error, term()}
  def verify(
        %{
          "tenantId" => tenant_id,
          "quarantineRecordId" => quarantine_record_id,
          "quarantineTaskId" => quarantine_task_id
        } = manifest,
        evidence_dir
      ) do
    with :ok <- authenticate_retained_quarantine(manifest),
         {:ok, _counts} <-
           StepAdapter.run(
             "jobs.drain",
             %{"queue" => "policy_dispatch"},
             %{tenant: %{id: tenant_id}}
           ),
         {:ok, result} <-
           Company.inspect_company(tenant_id,
             as_of: ~D[2026-07-15],
             evidence_dir: evidence_dir,
             expected_quarantine_ids: [quarantine_record_id],
             expected_inbox_task_ids: [quarantine_task_id]
           ) do
      if result.audit["status"] == "passed",
        do: {:ok, result},
        else: {:error, {:post_browser_audit_failed, result.audit}}
    end
  end

  @doc "Authenticates the exact retired quarantine record and tenant/source-linked inbox task."
  @spec authenticate_retained_quarantine(map()) :: :ok | {:error, term()}
  def authenticate_retained_quarantine(%{
        "tenantId" => tenant_id,
        "quarantineRecordId" => record_id,
        "quarantineRecord" => expected_record,
        "quarantineTaskId" => task_id,
        "quarantineTask" => expected_task
      }) do
    Environment.ensure_allowed!()

    TenantContext.with(tenant_id, fn ->
      Repo.with_tenant(tenant_id, fn ->
        record = Repo.get(QuarantineRecord, record_id)
        task = Repo.get(InboxTask, task_id)

        authenticate_retained_rows(
          record,
          task,
          tenant_id,
          expected_record,
          expected_task
        )
      end)
    end)
  end

  def authenticate_retained_quarantine(_manifest),
    do: {:error, :browser_quarantine_manifest_invalid}

  @doc "Builds the exact durable quarantine/task authority stored in a browser manifest."
  @spec retained_quarantine_authority(QuarantineRecord.t(), InboxTask.t()) :: map()
  def retained_quarantine_authority(%QuarantineRecord{} = record, %InboxTask{} = task) do
    %{
      "quarantineRecord" => quarantine_snapshot(record),
      "quarantineRecordId" => record.id,
      "quarantineTask" => inbox_task_snapshot(task),
      "quarantineTaskId" => task.id
    }
  end

  defp authenticate_retained_rows(
         %QuarantineRecord{} = record,
         %InboxTask{} = task,
         tenant_id,
         expected_record,
         expected_task
       ) do
    with :ok <- authenticate_retained_tenant(record, task, tenant_id),
         :ok <- authenticate_retained_link(record, task),
         :ok <- authenticate_retained_record(record, expected_record) do
      authenticate_retained_task(task, expected_task)
    end
  end

  defp authenticate_retained_rows(nil, _task, _tenant_id, _expected_record, _expected_task),
    do: {:error, :browser_quarantine_record_missing}

  defp authenticate_retained_rows(_record, nil, _tenant_id, _expected_record, _expected_task),
    do: {:error, :browser_quarantine_task_missing}

  defp authenticate_retained_tenant(record, task, tenant_id) do
    if record.tenant_id == tenant_id and task.tenant_id == tenant_id,
      do: :ok,
      else: {:error, :browser_quarantine_tenant_changed}
  end

  defp authenticate_retained_link(record, task) do
    if task.source_type == "quarantine_record" and task.source_id == record.id,
      do: :ok,
      else: {:error, :browser_quarantine_task_link_changed}
  end

  defp authenticate_retained_record(record, expected) do
    if expected["status"] == "open" and quarantine_snapshot(record) == expected,
      do: :ok,
      else: {:error, :browser_quarantine_record_changed}
  end

  defp authenticate_retained_task(task, expected) do
    if expected["status"] == "open" and inbox_task_snapshot(task) == expected,
      do: :ok,
      else: {:error, :browser_quarantine_task_changed}
  end

  @spec cleanup(String.t(), String.t()) :: :ok | {:error, term()}
  def cleanup(tenant_id, user_id) do
    Environment.ensure_allowed!()

    with {:ok, _tenant, user} <- validate_cleanup_target(tenant_id, user_id),
         {_deleted_jobs, nil} <-
           Repo.delete_all(
             from(job in Oban.Job, where: fragment("?->>'tenant_id'", job.args) == ^tenant_id)
           ),
         :ok <- Company.destroy(tenant_id),
         {:ok, _deleted_user} <- Repo.delete(user) do
      :ok
    end
  end

  defp validate_cleanup_target(tenant_id, user_id) do
    with {:ok, tenant} <- Tenants.get_tenant(tenant_id),
         true <- String.starts_with?(tenant.slug || "", Runner.scenario_slug_prefix()),
         %User{} = user <- Repo.get(User, user_id),
         true <- Regex.match?(~r/^browser-[0-9a-f-]+@example\.test$/, user.email || ""),
         {:ok, _membership} <- Accounts.get_tenant_user_for_user_and_tenant(user.id, tenant.id) do
      {:ok, tenant, user}
    else
      false -> {:error, :unsafe_browser_cleanup_target}
      nil -> {:error, :browser_cleanup_user_not_found}
      {:error, _reason} = error -> error
      _not_a_member -> {:error, :browser_cleanup_user_not_a_member}
    end
  end

  defp provision_bank_journey(tenant) do
    ConnectionDefaults.ensure_api_connection_id!(tenant)

    [bank_gl_account] =
      Ledger.list_canonical_accounts!(
        query: [filter: [slot: "bank"], limit: 1],
        tenant: tenant.id,
        authorize?: false
      )

    [expense_account] =
      Ledger.list_canonical_accounts!(
        query: [filter: [slot: "expense"], limit: 1],
        tenant: tenant.id,
        authorize?: false
      )

    with {:ok, account} <-
           Banking.create_bank_account(
             %{
               tenant_id: tenant.id,
               source_system: "browser_harness",
               source_id: "browser-bank-#{Ecto.UUID.generate()}",
               institution_name: "Scenario Bank",
               name: "Browser Operating Account",
               account_type: "checking",
               currency: tenant.functional_currency,
               gl_account_id: bank_gl_account.id
             },
             tenant: tenant.id,
             authorize?: false
           ),
         {:ok, transaction} <-
           Banking.create_bank_transaction(
             %{
               tenant_id: tenant.id,
               bank_account_id: account.id,
               source_system: "browser_harness",
               source_id: "browser-transaction-#{Ecto.UUID.generate()}",
               amount: Decimal.new("-42.00"),
               currency: tenant.functional_currency,
               posted_at: ~U[2026-07-01 12:00:00Z],
               description: "Browser workflow supplies",
               merchant_name: "Scenario Office Supply",
               transaction_type: "other",
               status: "pending"
             },
             tenant: tenant.id,
             authorize?: false
           ) do
      {:ok, %{account: account, transaction: transaction, expense_account: expense_account}}
    end
  end

  defp provision_quarantine_journey(tenant) do
    with {:ok, record} <-
           Quarantine.create(%{
             workflow: "inbound.invoice",
             reason: "invalid_payload",
             tenant_id: tenant.id,
             payload: %{"document_type" => "invoice", "payload" => %{}},
             details: %{"errors" => %{"invoice_id" => ["can't be blank"]}}
           }),
         {:ok, task} <-
           Inbox.get_task_for_source("quarantine_record", record.id,
             tenant: tenant.id,
             authorize?: false
           ) do
      {:ok, %{task: task, record: record}}
    end
  end

  defp quarantine_snapshot(record) do
    %{
      "details" => record.details,
      "id" => record.id,
      "importJobId" => record.import_job_id,
      "insertedAt" => timestamp_snapshot(record.inserted_at),
      "lastSeenAt" => DateTime.to_iso8601(record.last_seen_at),
      "occurrenceCount" => record.occurrence_count,
      "payload" => record.payload,
      "payloadHash" => record.payload_hash,
      "reason" => record.reason,
      "resolution" => record.resolution,
      "resolvedAt" => timestamp_snapshot(record.resolved_at),
      "resolvedBy" => record.resolved_by,
      "status" => to_string(record.status),
      "tenantId" => record.tenant_id,
      "updatedAt" => timestamp_snapshot(record.updated_at),
      "workflow" => record.workflow
    }
  end

  defp inbox_task_snapshot(task) do
    %{
      "description" => task.description,
      "id" => task.id,
      "insertedAt" => timestamp_snapshot(task.inserted_at),
      "metadata" => task.metadata,
      "priority" => to_string(task.priority),
      "resolutionNotes" => task.resolution_notes,
      "resolutionType" => optional_atom_snapshot(task.resolution_type),
      "resolvedAt" => timestamp_snapshot(task.resolved_at),
      "resolvedById" => task.resolved_by_id,
      "snoozedUntil" => timestamp_snapshot(task.snoozed_until),
      "sourceId" => task.source_id,
      "sourceType" => task.source_type,
      "status" => to_string(task.status),
      "taskType" => to_string(task.task_type),
      "tenantId" => task.tenant_id,
      "title" => task.title,
      "updatedAt" => timestamp_snapshot(task.updated_at)
    }
  end

  defp timestamp_snapshot(nil), do: nil
  defp timestamp_snapshot(timestamp), do: DateTime.to_iso8601(timestamp)

  defp optional_atom_snapshot(nil), do: nil
  defp optional_atom_snapshot(value), do: to_string(value)
end
