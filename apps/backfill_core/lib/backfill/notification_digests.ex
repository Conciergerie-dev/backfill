# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.NotificationDigests do
  @moduledoc """
  Aggregates tenant notification digests and formats digest notification copy.
  """

  import Ecto.Query
  require Ash.Query

  alias Backfill.Dashboard.DashboardData
  alias Backfill.Ledger.CurrencyResolution
  alias Backfill.Money.Currency
  alias Backfill.Repo
  alias Backfill.Timezones

  alias Backfill.Resources.{
    CanonicalVersion,
    ImportJob,
    QuarantineRecord,
    Tenant,
    TenantConnection
  }

  alias Backfill.Resources.Finance.{Account, Invoice, JournalEntry, JournalEntryLine}
  alias Backfill.Resources.Inbox.Task

  @default_timezone "America/New_York"
  @default_digest_settings %{"daily_enabled" => true, "weekly_enabled" => true}
  @attention_connection_statuses [:degraded, :unhealthy, :setup_failed]
  @gl_statuses [:posted, :pending_reversal, :reversed]

  def default_timezone, do: @default_timezone
  def default_settings, do: @default_digest_settings

  def enabled?(%Tenant{} = tenant, :daily), do: setting_enabled?(tenant, "daily_enabled", true)
  def enabled?(%Tenant{} = tenant, :weekly), do: setting_enabled?(tenant, "weekly_enabled", true)
  def enabled?(%Tenant{} = tenant, "daily"), do: enabled?(tenant, :daily)
  def enabled?(%Tenant{} = tenant, "weekly"), do: enabled?(tenant, :weekly)

  def timezone(%Tenant{timezone: timezone}) when is_binary(timezone) and timezone != "",
    do: timezone

  def timezone(%Tenant{}), do: @default_timezone

  def build(%Tenant{} = tenant, :daily, %Date{} = period_start) do
    {window_start, window_end} = utc_window(period_start, timezone(tenant))

    inbox = open_inbox_summary(tenant.id)
    quarantine = quarantine_summary(tenant.id, window_start, window_end)
    connections = connection_attention_summary(tenant.id)
    overdue = newly_overdue_invoice_summary(tenant.id, period_start)

    total =
      inbox.count + quarantine.count + connections.count + overdue.count

    sections = [
      daily_section("Open inbox tasks", inbox.count, inbox.description, "/inbox"),
      daily_section(
        "New quarantine items",
        quarantine.count,
        quarantine.description,
        "/quarantine"
      ),
      daily_section(
        "Connections need attention",
        connections.count,
        connections.description,
        "/connectors"
      ),
      daily_section("Newly overdue invoices", overdue.count, overdue.description, "/invoices")
    ]

    %{
      kind: :daily,
      type: :digest_daily,
      title: "Backfill: #{total} #{item_label(total)} need your attention",
      body: daily_body(tenant, period_start, total, sections),
      link: "/inbox",
      severity: :warning,
      empty?: total == 0,
      metadata: %{
        digest_kind: "daily",
        period_start: Date.to_iso8601(period_start),
        attention_count: total,
        open_inbox_count: inbox.count,
        quarantine_count: quarantine.count,
        connection_attention_count: connections.count,
        newly_overdue_invoice_count: overdue.count
      }
    }
  end

  def build(%Tenant{} = tenant, :weekly, %Date{} = period_start) do
    period_end = Date.add(period_start, 6)
    {window_start, window_end} = utc_window(period_start, timezone(tenant), 7)

    {cash_balance, cash_flow, invoice_summary, bill_summary} =
      Repo.with_tenant(tenant.id, fn ->
        {
          DashboardData.total_cash_balance(tenant.id),
          cash_flow_summary(tenant.id, period_start, period_end),
          DashboardData.invoice_summary(tenant.id),
          DashboardData.bill_summary(tenant.id)
        }
      end)

    inbox = weekly_inbox_summary(tenant.id, window_start, window_end)
    imports_run = imports_run_count(tenant.id, window_start, window_end)
    documents_processed = documents_processed_count(tenant.id, window_start, window_end)
    connector_health = worst_connector_health(tenant.id)

    %{
      kind: :weekly,
      type: :digest_weekly,
      title: "Your week in review - #{tenant.name}",
      body:
        weekly_body(%{
          tenant: tenant,
          period_start: period_start,
          period_end: period_end,
          cash_balance: cash_balance,
          money_in: cash_flow.money_in,
          money_out: cash_flow.money_out,
          outstanding_ar: invoice_summary.total_amount,
          outstanding_ap: bill_summary.total_amount,
          overdue_invoices: invoice_summary.overdue_count,
          documents_processed: documents_processed,
          inbox_completed: inbox.completed,
          inbox_pending: inbox.pending,
          imports_run: imports_run,
          connector_health: connector_health
        }),
      link: "/dashboard",
      severity: :info,
      empty?: false,
      metadata: %{
        digest_kind: "weekly",
        period_start: Date.to_iso8601(period_start),
        period_end: Date.to_iso8601(period_end),
        overdue_invoices: invoice_summary.overdue_count,
        inbox_pending: inbox.pending,
        imports_run: imports_run,
        connector_health: Atom.to_string(connector_health || :unknown)
      }
    }
  end

  def normalize_kind("daily"), do: {:ok, :daily}
  def normalize_kind("weekly"), do: {:ok, :weekly}
  def normalize_kind(:daily), do: {:ok, :daily}
  def normalize_kind(:weekly), do: {:ok, :weekly}
  def normalize_kind(other), do: {:error, {:unknown_digest_kind, other}}

  def period_start_for(:daily, %Date{} = local_date), do: Date.add(local_date, -1)

  def period_start_for(:weekly, %Date{} = local_date) do
    local_date
    |> Date.add(-(Date.day_of_week(local_date) - 1))
    |> Date.add(-7)
  end

  defp setting_enabled?(%Tenant{digest_settings: settings}, key, default) do
    settings = settings || @default_digest_settings
    atom_key = if key == "daily_enabled", do: :daily_enabled, else: :weekly_enabled

    case Map.get(settings, key, Map.get(settings, atom_key, default)) do
      false -> false
      "false" -> false
      _ -> true
    end
  end

  defp utc_window(%Date{} = start_date, timezone, day_count \\ 1) do
    start_dt = local_midnight_to_utc(start_date, timezone)
    end_dt = local_midnight_to_utc(Date.add(start_date, day_count), timezone)
    {start_dt, end_dt}
  end

  defp local_midnight_to_utc(%Date{} = date, timezone) do
    with {:error, :unknown_timezone} <- Timezones.local_midnight_to_utc(date, timezone),
         {:ok, datetime} <- Timezones.local_midnight_to_utc(date, @default_timezone) do
      datetime
    else
      {:ok, datetime} -> datetime
    end
  end

  defp open_inbox_summary(tenant_id) do
    tasks =
      Task
      |> Ash.Query.for_read(:read, %{}, authorize?: false)
      |> Ash.Query.filter(status in [:open, :in_progress])
      |> Ash.read!(tenant: tenant_id)

    by_type =
      tasks
      |> Enum.frequencies_by(& &1.task_type)
      |> Enum.map_join(", ", fn {task_type, count} -> "#{count} #{humanize_atom(task_type)}" end)

    high_count = Enum.count(tasks, &(&1.priority == :high))
    description = if high_count > 0, do: "#{by_type} (#{high_count} high priority)", else: by_type

    %{count: length(tasks), description: description}
  end

  defp quarantine_summary(tenant_id, window_start, window_end) do
    records =
      QuarantineRecord
      |> Ash.Query.for_read(:read, %{}, authorize?: false)
      |> Ash.Query.filter(
        status == :open and inserted_at >= ^window_start and inserted_at < ^window_end
      )
      |> Ash.read!(tenant: tenant_id)

    workflow =
      records
      |> Enum.frequencies_by(& &1.workflow)
      |> Enum.sort_by(fn {_workflow, count} -> count end, :desc)
      |> List.first()

    description =
      case workflow do
        {name, count} -> "#{count} in #{name}"
        nil -> ""
      end

    %{count: length(records), description: description}
  end

  defp connection_attention_summary(tenant_id) do
    connections =
      TenantConnection
      |> Ash.Query.for_read(:read, %{}, authorize?: false)
      |> Ash.Query.filter(enabled == true and health_status in ^@attention_connection_statuses)
      |> Ash.read!(tenant: tenant_id)

    description =
      connections
      |> Enum.map(&"#{&1.label} (#{humanize_atom(&1.health_status)})")
      |> Enum.take(3)
      |> Enum.join(", ")

    %{count: length(connections), description: description}
  end

  defp newly_overdue_invoice_summary(tenant_id, due_date) do
    invoices =
      Invoice
      |> Ash.Query.for_read(:read, %{}, authorize?: false)
      |> Ash.Query.filter(
        due_date == ^due_date and payment_status in [:unpaid, :partially_paid] and
          approval_status != :void
      )
      |> Ash.read!(tenant: tenant_id)

    totals_by_currency =
      invoices
      |> Enum.group_by(& &1.currency)
      |> Enum.sort_by(fn {currency, _invoices} -> currency end)
      |> Enum.map(fn {currency, currency_invoices} ->
        total =
          currency_invoices
          |> Enum.map(&(&1.balance_due || &1.total_amount || Decimal.new(0)))
          |> sum_decimals()

        format_money(total, currency)
      end)

    %{count: length(invoices), description: Enum.join(totals_by_currency, ", ")}
  end

  defp cash_flow_summary(tenant_id, period_start, period_end) do
    CurrencyResolution.ensure_resolved!(tenant_id, period_start, period_end)

    query =
      from(l in JournalEntryLine,
        join: e in JournalEntry,
        on: e.id == l.journal_entry_id and e.tenant_id == ^tenant_id,
        join: a in Account,
        on: a.id == l.account_id,
        where: l.tenant_id == ^tenant_id,
        where: e.status in ^@gl_statuses,
        where: e.entry_date >= ^period_start,
        where: e.entry_date <= ^period_end,
        where: a.type == "asset",
        where: a.slot in ["cash", "bank"] or a.sub_type == "bank",
        where: a.active == true,
        select: %{
          money_in: coalesce(sum(l.functional_debit_amount), 0),
          money_out: coalesce(sum(l.functional_credit_amount), 0)
        }
      )

    case Repo.one(query) do
      nil ->
        %{money_in: Decimal.new(0), money_out: Decimal.new(0)}

      %{money_in: money_in, money_out: money_out} ->
        %{money_in: ensure_decimal(money_in), money_out: ensure_decimal(money_out)}
    end
  end

  defp weekly_inbox_summary(tenant_id, window_start, window_end) do
    pending =
      Task
      |> Ash.Query.for_read(:read, %{}, authorize?: false)
      |> Ash.Query.filter(status in [:open, :in_progress])
      |> Ash.count!(tenant: tenant_id)

    completed =
      Task
      |> Ash.Query.for_read(:read, %{}, authorize?: false)
      |> Ash.Query.filter(
        status == :resolved and resolved_at >= ^window_start and resolved_at < ^window_end
      )
      |> Ash.count!(tenant: tenant_id)

    %{pending: pending, completed: completed}
  end

  defp imports_run_count(tenant_id, window_start, window_end) do
    ImportJob
    |> Ash.Query.for_read(:read, %{}, authorize?: false)
    |> Ash.Query.filter(completed_at >= ^window_start and completed_at < ^window_end)
    |> Ash.count!(tenant: tenant_id)
  end

  defp documents_processed_count(tenant_id, window_start, window_end) do
    CanonicalVersion
    |> Ash.Query.for_read(:read, %{}, authorize?: false)
    |> Ash.Query.filter(recorded_at >= ^window_start and recorded_at < ^window_end)
    |> Ash.count!(tenant: tenant_id)
  end

  defp worst_connector_health(tenant_id) do
    TenantConnection
    |> Ash.Query.for_read(:read, %{}, authorize?: false)
    |> Ash.Query.filter(enabled == true)
    |> Ash.read!(tenant: tenant_id)
    |> Enum.map(& &1.health_status)
    |> Enum.reduce(nil, fn status, worst -> worse_health(worst, status) end)
  end

  defp worse_health(nil, status), do: status

  defp worse_health(current, status) do
    if health_rank(status) > health_rank(current), do: status, else: current
  end

  defp health_rank(:setup_failed), do: 4
  defp health_rank(:unhealthy), do: 3
  defp health_rank(:degraded), do: 2
  defp health_rank(:unknown), do: 1
  defp health_rank(:healthy), do: 0
  defp health_rank(_), do: 0

  defp daily_section(_title, 0, _description, _link), do: nil

  defp daily_section(title, count, description, link) do
    detail =
      case description do
        "" -> "#{count}"
        nil -> "#{count}"
        description -> "#{count} - #{description}"
      end

    %{title: title, detail: detail, link: link}
  end

  defp daily_body(%Tenant{} = tenant, period_start, total, sections) do
    sections =
      sections
      |> Enum.reject(&is_nil/1)
      |> Enum.map_join("\n", &"- #{&1.title}: #{&1.detail}")

    """
    #{tenant.name} has #{total} #{item_label(total)} needing attention from #{Calendar.strftime(period_start, "%b %d")}.

    #{sections}
    """
    |> String.trim()
  end

  defp weekly_body(assigns) do
    """
    Here's your financial summary for #{format_date(assigns.period_start)} - #{format_date(assigns.period_end)}.

    Financial snapshot
    Cash balance: #{format_money(assigns.cash_balance, assigns.tenant.functional_currency)}
    Money in this week: +#{format_money(assigns.money_in, assigns.tenant.functional_currency)}
    Money out this week: -#{format_money(assigns.money_out, assigns.tenant.functional_currency)}
    Outstanding receivables: #{format_money(assigns.outstanding_ar, assigns.tenant.functional_currency)}
    Outstanding payables: #{format_money(assigns.outstanding_ap, assigns.tenant.functional_currency)}
    Overdue invoices: #{assigns.overdue_invoices}

    Activity this week
    #{assigns.documents_processed} documents processed
    #{assigns.inbox_completed} inbox tasks completed, #{assigns.inbox_pending} still pending
    #{assigns.imports_run} data imports run
    Connector status: #{connector_status(assigns.connector_health)}
    """
    |> String.trim()
  end

  defp item_label(1), do: "item"
  defp item_label(_), do: "items"

  defp humanize_atom(value) when is_atom(value) do
    value
    |> Atom.to_string()
    |> String.replace("_", " ")
  end

  defp humanize_atom(value), do: to_string(value)

  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%b %d, %Y")

  defp connector_status(nil), do: "No active connectors"
  defp connector_status(status), do: humanize_atom(status)

  defp format_money(nil, _currency), do: "Unavailable - see aging totals by currency"
  defp format_money(_value, nil), do: "Unavailable - unknown currency"

  defp format_money(value, currency) do
    value = value |> ensure_decimal() |> Currency.round!(currency)
    "#{Decimal.to_string(value, :normal)} #{currency}"
  end

  defp sum_decimals(values) do
    Enum.reduce(values, Decimal.new(0), fn value, acc ->
      Decimal.add(acc, ensure_decimal(value))
    end)
  end

  defp ensure_decimal(%Decimal{} = value), do: value
  defp ensure_decimal(nil), do: Decimal.new(0)
  defp ensure_decimal(value), do: Decimal.new(value)
end
