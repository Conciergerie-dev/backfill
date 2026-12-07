# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Audit.Operations do
  @moduledoc false

  import Ecto.Query

  alias Backfill.Repo
  alias Backfill.Resources.{AuditLog, QuarantineRecord, TenantConnection, TenantSyncCursor}
  alias Backfill.Resources.Inbox.Task, as: InboxTask
  alias Backfill.Testing.Check
  alias Backfill.Webhooks.OutboundDelivery

  @spec no_unexpected_quarantine(String.t(), [String.t()]) :: map()
  def no_unexpected_quarantine(tenant_id, expected_record_ids \\ []) do
    records =
      Repo.all(
        from(record in QuarantineRecord,
          where:
            record.tenant_id == ^tenant_id and record.status in [:open, :investigating, :failed],
          select: record.id
        )
      )

    expected_record_ids = MapSet.new(expected_record_ids)

    {expected_records, unexpected_records} =
      Enum.split_with(records, &MapSet.member?(expected_record_ids, &1))

    missing_records =
      expected_record_ids
      |> MapSet.difference(MapSet.new(expected_records))
      |> MapSet.to_list()

    valid? = unexpected_records == [] and missing_records == []

    Check.result("operations.no_unexpected_quarantine", valid?,
      expected: %{missing_expected_quarantines: 0, unexpected_quarantines: 0},
      actual: %{
        expected_quarantines: length(expected_records),
        missing_expected_quarantines: length(missing_records),
        unexpected_quarantines: length(unexpected_records)
      },
      record_ids: Enum.sort(unexpected_records ++ missing_records),
      message: quarantine_result_message(unexpected_records, missing_records)
    )
  end

  @spec no_failed_jobs(String.t()) :: map()
  def no_failed_jobs(tenant_id) do
    jobs =
      Repo.all(
        from(job in Oban.Job,
          where:
            job.state in ["discarded", "cancelled", "retryable"] and
              fragment("?->>'tenant_id'", job.args) == ^tenant_id,
          select: job.id
        )
      )

    Check.result("operations.no_failed_jobs", jobs == [],
      expected: %{failed_jobs: 0},
      actual: %{failed_jobs: length(jobs)},
      record_ids: Enum.map(jobs, &to_string/1),
      message:
        if(jobs == [],
          do: "no discarded, cancelled, or retryable tenant jobs remain",
          else: "#{length(jobs)} discarded, cancelled, or retryable tenant jobs remain"
        )
    )
  end

  @spec no_unexpected_inbox(String.t(), [String.t()]) :: map()
  def no_unexpected_inbox(tenant_id, expected_task_ids \\ []) do
    tasks =
      Repo.all(
        from(task in InboxTask,
          where: task.tenant_id == ^tenant_id,
          where: task.status in [:open, :in_progress, :snoozed],
          where: task.task_type in [:import_error, :policy_failure],
          select: task.id
        )
      )

    expected_task_ids = MapSet.new(expected_task_ids)

    {expected_tasks, unexpected_tasks} =
      Enum.split_with(tasks, &MapSet.member?(expected_task_ids, &1))

    missing_tasks =
      expected_task_ids
      |> MapSet.difference(MapSet.new(expected_tasks))
      |> MapSet.to_list()

    valid? = unexpected_tasks == [] and missing_tasks == []

    Check.result("operations.no_unexpected_inbox", valid?,
      expected: %{missing_expected_error_tasks: 0, unexpected_error_tasks: 0},
      actual: %{
        expected_error_tasks: length(expected_tasks),
        missing_expected_error_tasks: length(missing_tasks),
        unexpected_error_tasks: length(unexpected_tasks)
      },
      record_ids: Enum.sort(unexpected_tasks ++ missing_tasks),
      message: inbox_result_message(unexpected_tasks, missing_tasks)
    )
  end

  defp quarantine_result_message([], []), do: "no unexpected quarantine records remain"

  defp quarantine_result_message(unexpected, missing) do
    "#{length(unexpected)} unexpected and #{length(missing)} missing expected quarantine records"
  end

  defp inbox_result_message([], []),
    do: "no unresolved import or policy-failure inbox tasks remain"

  defp inbox_result_message(unexpected, missing) do
    "#{length(unexpected)} unexpected and #{length(missing)} missing expected inbox tasks"
  end

  @spec cursors_consistent(String.t()) :: map()
  def cursors_consistent(tenant_id) do
    invalid =
      Repo.all(
        from(cursor in TenantSyncCursor,
          left_join: connection in TenantConnection,
          on:
            connection.tenant_id == cursor.tenant_id and
              connection.connector == cursor.connector and
              connection.connection_id == cursor.connection_id,
          where: cursor.tenant_id == ^tenant_id,
          where:
            (not is_nil(cursor.last_synced_at) and
               (is_nil(cursor.cursor_value) or cursor.cursor_value == "")) or
              (is_nil(cursor.last_synced_at) and not is_nil(cursor.cursor_value)) or
              is_nil(connection.id),
          select: cursor.id
        )
      )

    Check.result("operations.cursors_consistent", invalid == [],
      expected: %{invalid_cursors: 0},
      actual: %{invalid_cursors: length(invalid)},
      record_ids: invalid,
      message:
        if(invalid == [],
          do: "connector cursors have committed timestamps and matching tenant connections",
          else: "#{length(invalid)} connector cursors have inconsistent committed state"
        )
    )
  end

  @spec audit_attribution(String.t()) :: map()
  def audit_attribution(tenant_id) do
    invalid =
      Repo.all(
        from(log in AuditLog,
          where: log.tenant_id == ^tenant_id,
          where: log.actor_type in ["user", "api"] and is_nil(log.actor_id),
          select: log.id
        )
      )

    Check.result("operations.audit_attribution", invalid == [],
      expected: %{unattributed_user_or_api_actions: 0},
      actual: %{unattributed_user_or_api_actions: length(invalid)},
      record_ids: invalid,
      message:
        if(invalid == [],
          do: "all user and API audit events retain actor attribution",
          else: "#{length(invalid)} user or API audit events are missing actor attribution"
        )
    )
  end

  @spec no_unexpected_egress(String.t()) :: map()
  def no_unexpected_egress(tenant_id) do
    deliveries =
      Repo.all(
        from(delivery in OutboundDelivery,
          where: delivery.tenant_id == ^tenant_id,
          select: delivery.id
        )
      )

    Check.result("operations.no_unexpected_egress", deliveries == [],
      expected: %{outbound_webhook_deliveries: 0},
      actual: %{outbound_webhook_deliveries: length(deliveries)},
      record_ids: deliveries,
      message:
        if(deliveries == [],
          do: "no outbound webhook deliveries were attempted",
          else: "#{length(deliveries)} outbound webhook deliveries were attempted"
        )
    )
  end

  @spec rls_enforced() :: map()
  def rls_enforced do
    rows =
      Repo.query!(
        """
        SELECT c.relname, c.relrowsecurity, c.relforcerowsecurity,
               EXISTS (
                 SELECT 1 FROM pg_policies p
                 WHERE p.schemaname = n.nspname
                   AND p.tablename = c.relname
                   AND p.policyname = 'tenant_isolation'
               ) AS has_policy
        FROM pg_class c
        JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relkind = 'r'
          AND EXISTS (
            SELECT 1 FROM information_schema.columns col
            WHERE col.table_schema = n.nspname
              AND col.table_name = c.relname
              AND col.column_name = 'tenant_id'
          )
        ORDER BY c.relname
        """,
        []
      ).rows

    invalid =
      for [table, enabled?, forced?, policy?] <- rows,
          not (enabled? and forced? and policy?),
          do: table

    Check.result("tenancy.rls_enforced", invalid == [],
      expected: %{invalid_tenant_tables: 0},
      actual: %{tables_checked: length(rows), invalid_tenant_tables: length(invalid)},
      record_ids: invalid,
      message:
        if(invalid == [],
          do:
            "all #{length(rows)} tenant-scoped tables enable and force RLS with tenant_isolation",
          else: "tenant RLS is incomplete on: #{Enum.join(invalid, ", ")}"
        )
    )
  end
end
