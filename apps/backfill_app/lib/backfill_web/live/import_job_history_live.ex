# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ImportJobHistoryLive do
  @moduledoc """
  Import job history browser with email-client layout.

  Features:
  - Virtualized infinite scroll using Phoenix streams
  - Filtering by status, connector, connection, stream, date range
  - Job detail view with real-time progress
  - Pause/Resume/Cancel/Retry controls
  """
  use BackfillWeb, :live_view

  alias Ash
  alias Ash.Query
  alias Backfill.Documents.ListPage
  alias Backfill.Imports
  alias Backfill.Permissions
  alias Backfill.Resources.ImportJob
  alias BackfillWeb.Components.Badge
  alias BackfillWeb.Components.DateRangePicker
  alias BackfillWeb.Components.ListPage.DetailPane
  alias BackfillWeb.Helpers.Formatting

  @per_page 20
  @stream_routes %{
    "invoices" => [{"View Invoices", "/invoices"}],
    "customers" => [{"View Customers", "/customers"}],
    "payments" => [{"View Payments", "/payments"}],
    "credit_memos" => [{"View Credit Memos", "/credit-memos"}],
    "expenses" => [{"View Expenses", "/expenses"}],
    "credit_card_credits" => [{"View Expenses", "/expenses"}],
    "vendors" => [{"View Vendors", "/vendors"}],
    "journal_entries" => [{"View Journal Entries", "/ledger"}],
    "bank_accounts" => [{"View Banking", "/banking"}],
    "credit_accounts" => [{"View Banking", "/banking"}],
    "bank_transactions" => [{"View Banking", "/banking"}]
  }

  @percent_scale 100

  @impl true
  def mount(_params, _session, socket) do
    tenant = socket.assigns[:tenant] || socket.assigns[:selected_tenant]

    socket =
      socket
      |> assign(:tenant, tenant)
      |> assign(
        :can_manage_imports,
        Permissions.has_permission?(socket.assigns[:actor], "finance:write")
      )
      |> assign(:current_page, :imports)
      |> assign(:page_title, "Import History")
      |> assign(:page, 1)
      |> assign(:per_page, @per_page)
      |> assign(:end_of_timeline?, false)
      |> assign(:loading, false)
      |> assign(:total_count, 0)
      |> assign(:total_pages, 1)
      # Filters
      |> assign(:status_filter, "")
      |> assign(:connector_filter, "")
      |> assign(:connection_filter, "")
      |> assign(:stream_filter, "")
      |> assign(:date_from, "")
      |> assign(:date_to, "")
      |> assign(:sort_by, :inserted_at)
      |> assign(:sort_order, :desc)
      # Selection state
      |> assign(:selected_id, nil)
      |> assign(:selected_job, nil)
      # Detail pane state
      |> assign(:detail_expanded, false)
      # Track job IDs for list
      |> assign(:job_ids, [])
      # Filter dropdown options
      |> assign(:connectors, [])
      |> assign(:connections, [])
      |> assign(:stream_options, [])
      |> stream(:jobs, [])

    socket =
      if connected?(socket) do
        socket |> load_filter_options() |> reset_and_load_jobs()
      else
        socket
      end

    # Job selection handled in handle_params (called automatically after mount)
    {:ok, socket}
  end

  @impl true
  def handle_event("filter_change", params, socket) do
    {:noreply,
     socket
     |> assign(:status_filter, params["status"] || "")
     |> assign(:connector_filter, params["connector"] || "")
     |> assign(:connection_filter, params["connection"] || "")
     |> assign(:stream_filter, params["stream"] || "")
     |> assign(:date_from, params["date_from"] || "")
     |> assign(:date_to, params["date_to"] || "")
     |> assign(:page, 1)
     |> assign(:end_of_timeline?, false)
     |> reset_and_load_jobs()}
  end

  @impl true
  def handle_event("clear_filters", _, socket) do
    {:noreply,
     socket
     |> assign(:status_filter, "")
     |> assign(:connector_filter, "")
     |> assign(:connection_filter, "")
     |> assign(:stream_filter, "")
     |> assign(:date_from, "")
     |> assign(:date_to, "")
     |> assign(:page, 1)
     |> assign(:end_of_timeline?, false)
     |> reset_and_load_jobs()}
  end

  @impl true
  def handle_event("select", %{"id" => job_id}, socket) do
    {:noreply, push_patch(socket, to: ~p"/imports/#{job_id}")}
  end

  @impl true
  def handle_event("close_detail", _, socket) do
    {:noreply,
     socket
     |> assign(:selected_id, nil)
     |> assign(:selected_job, nil)
     |> assign(:detail_expanded, false)
     |> push_patch(to: ~p"/imports")}
  end

  @impl true
  def handle_event("toggle_detail_expand", _params, socket) do
    {:noreply, assign(socket, :detail_expanded, !socket.assigns.detail_expanded)}
  end

  @impl true
  def handle_event("next_page", _, socket) do
    if socket.assigns.page < socket.assigns.total_pages do
      {:noreply,
       socket
       |> assign(:page, socket.assigns.page + 1)
       |> reset_and_load_jobs()}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("prev_page", _, socket) do
    if socket.assigns.page > 1 do
      {:noreply,
       socket
       |> assign(:page, socket.assigns.page - 1)
       |> reset_and_load_jobs()}
    else
      {:noreply, socket}
    end
  end

  # Job control events
  @impl true
  def handle_event("pause", _, socket) do
    job = socket.assigns.selected_job
    tenant_id = current_tenant_id(socket)

    case Imports.pause_import(job.id, tenant_id, actor: socket.assigns[:actor]) do
      {:ok, updated_job} ->
        {:noreply,
         socket
         |> assign(:selected_job, updated_job)
         |> update_job_in_stream(updated_job)
         |> put_flash(:success, "Import job paused successfully")}

      {:error, reason} ->
        {:noreply,
         socket
         |> put_flash(:error, "Failed to pause import: #{inspect(reason)}")}
    end
  end

  @impl true
  def handle_event("resume", _, socket) do
    job = socket.assigns.selected_job
    tenant_id = current_tenant_id(socket)

    case Imports.resume_import(job.id, tenant_id, actor: socket.assigns[:actor]) do
      {:ok, _oban_job} ->
        {:ok, updated_job} =
          Ash.get(ImportJob, job.id, tenant: tenant_id, actor: socket.assigns[:actor])

        if updated_job.status == :running do
          Phoenix.PubSub.subscribe(Backfill.PubSub, "import_job:#{updated_job.id}")
        end

        {:noreply,
         socket
         |> assign(:selected_job, updated_job)
         |> update_job_in_stream(updated_job)
         |> put_flash(:success, "Import job resumed successfully")}

      {:error, reason} ->
        {:noreply,
         socket
         |> put_flash(:error, "Failed to resume import: #{inspect(reason)}")}
    end
  end

  @impl true
  def handle_event("cancel", _, socket) do
    job = socket.assigns.selected_job
    tenant_id = current_tenant_id(socket)

    case Imports.cancel_import(job.id, tenant_id, actor: socket.assigns[:actor]) do
      {:ok, updated_job} ->
        {:noreply,
         socket
         |> assign(:selected_job, updated_job)
         |> update_job_in_stream(updated_job)
         |> put_flash(:success, "Import job cancelled successfully")}

      {:error, reason} ->
        {:noreply,
         socket
         |> put_flash(:error, "Failed to cancel import: #{inspect(reason)}")}
    end
  end

  @impl true
  def handle_event("refresh", _, socket) do
    job = socket.assigns.selected_job
    tenant_id = current_tenant_id(socket)

    case Ash.get(ImportJob, job.id, tenant: tenant_id, actor: socket.assigns[:actor]) do
      {:ok, updated_job} ->
        {:noreply,
         socket
         |> assign(:selected_job, updated_job)
         |> update_job_in_stream(updated_job)}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  def handle_event("sort", %{"field" => field}, socket) do
    field_atom = String.to_existing_atom(field)

    {sort_by, sort_order} =
      if socket.assigns.sort_by == field_atom do
        {field_atom, if(socket.assigns.sort_order == :asc, do: :desc, else: :asc)}
      else
        {field_atom, :desc}
      end

    {:noreply,
     socket
     |> assign(:sort_by, sort_by)
     |> assign(:sort_order, sort_order)
     |> assign(:page, 1)
     |> reset_and_load_jobs()}
  end

  @impl true
  def handle_params(%{"job_id" => job_id}, _uri, socket) do
    if connected?(socket) do
      tenant_id = current_tenant_id(socket)

      case Ash.get(ImportJob, job_id, tenant: tenant_id, actor: socket.assigns[:actor]) do
        {:ok, job} ->
          # Subscribe to job updates if running
          if job.status == :running do
            Phoenix.PubSub.subscribe(Backfill.PubSub, "import_job:#{job.id}")
          end

          {:noreply,
           socket
           |> assign(:selected_id, job.id)
           |> assign(:selected_job, job)}

        {:error, _} ->
          {:noreply, socket |> put_flash(:error, "Import job not found")}
      end
    else
      {:noreply,
       socket
       |> assign(:selected_id, job_id)
       |> assign(:selected_job, nil)}
    end
  end

  def handle_params(_params, _uri, socket) do
    {:noreply, socket}
  end

  @impl true
  def handle_info({"filter_change", params}, socket) do
    # Handle filter changes from LiveComponents (e.g., DateRangePicker)
    {:noreply,
     socket
     |> assign(:date_from, params["date_from"] || socket.assigns.date_from || "")
     |> assign(:date_to, params["date_to"] || socket.assigns.date_to || "")
     |> assign(:page, 1)
     |> assign(:end_of_timeline?, false)
     |> reset_and_load_jobs()}
  end

  @impl true
  def handle_info({:import_progress, job_id, progress}, socket) do
    if socket.assigns.selected_job && socket.assigns.selected_job.id == job_id do
      progress =
        case progress do
          %{progress_percent: pct} when is_float(pct) ->
            Map.put(progress, :progress_percent, Decimal.from_float(pct))

          _ ->
            progress
        end

      updated_job = Map.merge(socket.assigns.selected_job, progress)

      {:noreply,
       socket
       |> assign(:selected_job, updated_job)
       |> update_job_in_stream(updated_job)}
    else
      {:noreply, socket}
    end
  end

  # Private functions

  defp load_filter_options(socket) do
    tenant_id = current_tenant_id(socket)

    all_jobs =
      ImportJob
      |> Query.for_read(:read, %{}, tenant: tenant_id, actor: socket.assigns[:actor])
      |> Query.select([:connector, :connection_id, :stream])
      |> Ash.read!()

    {connector_set, connection_set, stream_set} =
      Enum.reduce(all_jobs, {MapSet.new(), MapSet.new(), MapSet.new()}, fn job,
                                                                           {conns, conn_ids,
                                                                            streams} ->
        {
          MapSet.put(conns, job.connector),
          MapSet.put(conn_ids, job.connection_id),
          MapSet.put(streams, job.stream)
        }
      end)

    connectors = connector_set |> MapSet.to_list() |> Enum.sort()
    connections = connection_set |> MapSet.to_list() |> Enum.sort()
    stream_options = stream_set |> MapSet.to_list() |> Enum.sort()

    socket
    |> assign(:connectors, connectors)
    |> assign(:connections, connections)
    |> assign(:stream_options, stream_options)
  end

  defp reset_and_load_jobs(socket) do
    tenant_id = current_tenant_id(socket)
    assigns = socket.assigns

    filters =
      Map.take(assigns, [
        :status_filter,
        :connector_filter,
        :connection_filter,
        :stream_filter,
        :date_from,
        :date_to
      ])

    query =
      Imports.history_query(
        tenant_id,
        assigns[:actor],
        filters,
        {assigns.sort_by, assigns.sort_order}
      )

    case ListPage.read(query, assigns.page, assigns.per_page) do
      {:ok, jobs, total_count} ->
        total_pages = max(1, ceil(total_count / socket.assigns.per_page))

        job_ids = Enum.map(jobs, & &1.id)
        end_of_timeline? = length(jobs) < socket.assigns.per_page

        socket
        |> assign(:total_count, total_count)
        |> assign(:total_pages, total_pages)
        |> assign(:job_ids, job_ids)
        |> assign(:end_of_timeline?, end_of_timeline?)
        |> stream(:jobs, jobs, reset: true)

      {:error, _reason} ->
        put_flash(socket, :error, "Could not load import history. Please try again.")
    end
  end

  defp update_job_in_stream(socket, job) do
    stream_insert(socket, :jobs, job)
  end

  defp current_tenant_id(socket) do
    case socket.assigns do
      %{tenant: %_{id: id}} -> id
      %{selected_tenant: %_{id: id}} -> id
      %{tenant: id} when is_binary(id) -> id
      _ -> nil
    end
  end

  defp sort_indicator(assigns) do
    ~H"""
    <%= if @sort_by == @field do %>
      <.icon
        name={if @sort_order == :asc, do: "hero-chevron-up", else: "hero-chevron-down"}
        class="size-3"
      />
    <% else %>
      <.icon name="hero-chevron-up-down" class="size-3 opacity-30" />
    <% end %>
    """
  end

  defp has_filters?(assigns) do
    assigns.status_filter != "" ||
      assigns.connector_filter != "" ||
      assigns.connection_filter != "" ||
      assigns.stream_filter != "" ||
      assigns.date_from != "" ||
      assigns.date_to != ""
  end

  defp show_timing?(job) do
    Enum.any?(
      [
        job.fetch_started_at,
        job.fetch_ended_at,
        job.transform_started_at,
        job.transform_ended_at,
        job.persist_started_at,
        job.persist_ended_at
      ],
      &(!is_nil(&1))
    )
  end

  defp timing_breakdown(job) do
    phases = [
      {"Fetch", duration_ms(job.fetch_started_at, job.fetch_ended_at)},
      {"Transform", duration_ms(job.transform_started_at, job.transform_ended_at)},
      {"Persist", duration_ms(job.persist_started_at, job.persist_ended_at)}
    ]

    durations = for {label, ms} <- phases, is_integer(ms), do: {label, ms}
    total = Enum.reduce(durations, 0, fn {_label, ms}, sum -> sum + ms end)

    rows =
      for {label, ms} <- durations,
          do:
            {label, ms, if(total > 0, do: Float.round(ms / total * @percent_scale, 1), else: 0.0)}

    {rows, if(durations != [], do: total)}
  end

  defp duration_ms(%DateTime{} = start_at, %DateTime{} = end_at) do
    DateTime.diff(end_at, start_at, :millisecond)
  end

  defp duration_ms(_, _), do: nil

  defp total_elapsed_ms(job) do
    start_at = job.started_at
    end_at = job.completed_at || (job.status == :running && DateTime.utc_now())

    case {start_at, end_at} do
      {%DateTime{} = s, %DateTime{} = e} -> DateTime.diff(e, s, :millisecond)
      _ -> nil
    end
  end

  defp format_duration_ms(nil), do: "N/A"

  defp format_duration_ms(ms) when is_integer(ms) do
    seconds = div(ms, 1000)
    minutes = div(seconds, 60)
    rem_seconds = rem(seconds, 60)

    cond do
      minutes > 0 -> "#{minutes}m #{rem_seconds}s"
      seconds > 0 -> "#{seconds}s"
      true -> "<1s"
    end
  end

  defp format_percent(nil), do: nil
  defp format_percent(%Decimal{} = d), do: Decimal.to_float(d) |> Float.round(1)
  defp format_percent(n) when is_number(n), do: Float.round(n, 1)

  defp status_variant(:scheduled), do: "default"
  defp status_variant(:pending), do: "warning"
  defp status_variant(:running), do: "info"
  defp status_variant(:paused), do: "warning"
  defp status_variant(:completed), do: "success"
  defp status_variant(:failed), do: "error"
  defp status_variant(:cancelled), do: "default"
  defp status_variant(_), do: "default"

  defp status_label(:scheduled), do: "Scheduled"
  defp status_label(:pending), do: "Pending"
  defp status_label(:running), do: "Running"
  defp status_label(:paused), do: "Paused"
  defp status_label(:completed), do: "Completed"
  defp status_label(:failed), do: "Failed"
  defp status_label(:cancelled), do: "Cancelled"
  defp status_label(status), do: String.capitalize(to_string(status))

  defp job_type_label(%{job_type: :scheduled, schedule: schedule}) when not is_nil(schedule) do
    cron_to_frequency(schedule)
  end

  defp job_type_label(%{job_type: type}), do: String.capitalize(to_string(type)) <> " import"

  defp cron_to_frequency("0 * * * *"), do: "Runs hourly"
  defp cron_to_frequency("0 2 * * *"), do: "Runs daily"
  defp cron_to_frequency("0 2 * * 1"), do: "Runs weekly"
  defp cron_to_frequency("0 2 1 * *"), do: "Runs monthly"
  defp cron_to_frequency(_), do: "Scheduled import"

  defp stream_to_routes(stream), do: Map.get(@stream_routes, stream, [])

  defp dry_run_job?(%{config: %{"dryRun" => true}}), do: true
  defp dry_run_job?(%{config: %{"dry_run" => true}}), do: true
  defp dry_run_job?(_job), do: false

  defp connector_response_preview(%{
         config_snapshot: %{"lastResponse" => %{"preview" => preview}}
       })
       when is_list(preview),
       do: preview

  defp connector_response_preview(_job), do: []

  defp connector_response_preview_truncated?(%{
         config_snapshot: %{"lastResponse" => %{"previewTruncated" => true}}
       }),
       do: true

  defp connector_response_preview_truncated?(_job), do: false

  defp preview_document_label(%{"documentType" => document_type}) when is_binary(document_type) do
    document_type
    |> String.replace("_", " ")
    |> String.capitalize()
  end

  defp preview_document_label(_row), do: "Record"

  defp preview_source(row) do
    row["sourceId"] || row["documentId"] || row["idempotencyKey"]
  end

  defp preview_description(%{"payload" => %{} = payload}) do
    payload["description"] || payload["merchant_name"] || payload["name"] ||
      payload["transaction_id"] || payload["bank_account_id"] || "Observed row"
  end

  defp preview_description(%{"reason" => reason}) when is_binary(reason), do: reason
  defp preview_description(row), do: preview_source(row) || "Observed row"

  defp preview_secondary(%{"payload" => %{} = payload}) do
    [
      payload["posted_at"] && short_date(payload["posted_at"]),
      payload["transaction_type"],
      payload["account_type"],
      payload["bank_account_id"]
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" - ")
    |> case do
      "" -> "No additional details"
      details -> details
    end
  end

  defp preview_secondary(%{"reason" => reason}) when is_binary(reason), do: reason
  defp preview_secondary(_row), do: "No additional details"

  defp preview_amount(%{"payload" => %{"amount" => amount, "currency" => currency}})
       when not is_nil(amount) do
    [currency, amount]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
  end

  defp preview_amount(%{"payload" => %{"current_balance" => amount}})
       when not is_nil(amount),
       do: to_string(amount)

  defp preview_amount(_row), do: "-"

  defp preview_status_label(%{"status" => status}) when is_binary(status) do
    status
    |> String.replace("_", " ")
    |> String.capitalize()
  end

  defp preview_status_label(_row), do: "Observed"

  defp preview_status_variant(%{"status" => status}) when status in ["failed", "error"],
    do: "error"

  defp preview_status_variant(%{"status" => "skipped"}), do: "warning"
  defp preview_status_variant(%{"status" => "observed"}), do: "info"
  defp preview_status_variant(_row), do: "success"

  defp short_date(value) when is_binary(value) do
    case String.split(value, "T", parts: 2) do
      [date, _time] -> date
      [date] -> date
    end
  end

  defp short_date(value), do: to_string(value)

  @impl true
  def render(assigns) do
    ~H"""
    <div class="h-full flex flex-col bg-base-200">
      <%!-- Header --%>
      <div class="px-6 py-4 bg-base-100 border-b border-neutral">
        <div class="flex items-center justify-between gap-4">
          <div class="flex items-center gap-4">
            <h1 class="text-xl font-semibold text-base-content">Import Jobs</h1>
          </div>
        </div>
      </div>

      <%!-- Filters --%>
      <div class="px-6 py-3 bg-base-100 border-b border-neutral">
        <form phx-change="filter_change" class="flex flex-wrap gap-4 items-end">
          <.live_component
            module={DateRangePicker}
            id="import-history-date-picker"
            from_key={:date_from}
            to_key={:date_to}
            from_value={@date_from}
            to_value={@date_to}
            label="Date"
            filter_event="filter_change"
          />

          <.styled_select
            name="status"
            value={@status_filter}
            label="Status"
            options={[
              {"All Statuses", ""},
              {"Scheduled", "scheduled"},
              {"Pending", "pending"},
              {"Running", "running"},
              {"Paused", "paused"},
              {"Completed", "completed"},
              {"Failed", "failed"},
              {"Cancelled", "cancelled"}
            ]}
            wrapper_class="flex-1 min-w-[120px] max-w-[160px]"
          />

          <.styled_select
            name="connector"
            value={@connector_filter}
            label="Connector"
            options={[{"All Connectors", ""} | Enum.map(@connectors, &{String.capitalize(&1), &1})]}
            wrapper_class="flex-1 min-w-[120px] max-w-[160px]"
          />

          <.styled_select
            name="stream"
            value={@stream_filter}
            label="Stream"
            options={[{"All Streams", ""} | Enum.map(@stream_options, &{&1, &1})]}
            wrapper_class="flex-1 min-w-[120px] max-w-[160px]"
          />

          <%= if has_filters?(assigns) do %>
            <button
              type="button"
              phx-click="clear_filters"
              class="px-3 py-2 text-sm text-base-content/70 hover:text-base-content"
            >
              Clear
            </button>
          <% end %>
        </form>
      </div>

      <%!-- Content: Table + Detail --%>
      <div class="flex-1 flex overflow-hidden relative">
        <%!-- Job Table --%>
        <div class={[
          "flex flex-col bg-base-100 overflow-hidden w-full",
          @selected_job && "lg:w-1/2"
        ]}>
          <div class="flex-1 overflow-auto">
            <table class="w-full">
              <thead class="sticky top-0 bg-base-200 z-10">
                <tr class="text-left text-xs font-medium text-base-content/60 uppercase">
                  <th class="px-4 py-3 cursor-pointer hover:text-base-content select-none" phx-click="sort" phx-value-field="connector">
                    <div class="flex items-center gap-1">
                      Connector
                      <.sort_indicator field={:connector} sort_by={@sort_by} sort_order={@sort_order} />
                    </div>
                  </th>
                  <th class="px-4 py-3 cursor-pointer hover:text-base-content select-none" phx-click="sort" phx-value-field="stream">
                    <div class="flex items-center gap-1">
                      Stream
                      <.sort_indicator field={:stream} sort_by={@sort_by} sort_order={@sort_order} />
                    </div>
                  </th>
                  <th class="px-4 py-3 cursor-pointer hover:text-base-content select-none" phx-click="sort" phx-value-field="status">
                    <div class="flex items-center gap-1">
                      Status
                      <.sort_indicator field={:status} sort_by={@sort_by} sort_order={@sort_order} />
                    </div>
                  </th>
                  <th class="px-4 py-3 text-right cursor-pointer hover:text-base-content select-none" phx-click="sort" phx-value-field="items_imported">
                    <div class="flex items-center justify-end gap-1">
                      Imported
                      <.sort_indicator field={:items_imported} sort_by={@sort_by} sort_order={@sort_order} />
                    </div>
                  </th>
                  <th class="px-4 py-3 text-right cursor-pointer hover:text-base-content select-none" phx-click="sort" phx-value-field="items_failed">
                    <div class="flex items-center justify-end gap-1">
                      Failed
                      <.sort_indicator field={:items_failed} sort_by={@sort_by} sort_order={@sort_order} />
                    </div>
                  </th>
                  <th class="px-4 py-3 cursor-pointer hover:text-base-content select-none" phx-click="sort" phx-value-field="inserted_at">
                    <div class="flex items-center gap-1">
                      Date
                      <.sort_indicator field={:inserted_at} sort_by={@sort_by} sort_order={@sort_order} />
                    </div>
                  </th>
                </tr>
              </thead>
              <tbody id="job-list" phx-update="stream">
                <tr
                  :for={{dom_id, job} <- @streams.jobs}
                  id={dom_id}
                  data-id={job.id}
                  phx-click={
                    JS.push("select", value: %{id: job.id})
                    |> JS.remove_class("bg-primary/10 selected", to: "#job-list tr.selected")
                    |> JS.add_class("bg-primary/10 selected")
                  }
                  class={[
                    "border-b border-neutral last:border-b-0 hover:bg-base-200/50 cursor-pointer transition-colors",
                    @selected_id == job.id && "bg-primary/10 selected"
                  ]}
                >
                  <td class="px-4 py-3 text-sm text-base-content font-medium">
                    {String.capitalize(job.connector)}
                  </td>
                  <td class="px-4 py-3 text-sm text-base-content/70">
                    {job.stream}
                  </td>
                  <td class="px-4 py-3">
                    <div class="flex items-center gap-2">
                      <Badge.badge variant={status_variant(job.status)} size="sm">
                        {status_label(job.status)}
                      </Badge.badge>
                      <%= if job.job_type == :scheduled and job.status != :scheduled do %>
                        <span class="inline-flex items-center px-1.5 py-0.5 rounded text-xs font-medium bg-info/20 text-info">
                          Recurring
                        </span>
                      <% end %>
                    </div>
                    <%= if job.status == :scheduled && job.next_run_at do %>
                      <p class="text-xs text-base-content/50 mt-0.5">
                        Next: {Formatting.format_datetime(job.next_run_at)}
                      </p>
                    <% end %>
                    <%= if job.status == :running && job.progress_percent do %>
                      <progress
                        class="progress progress-primary w-24 h-1 mt-1"
                        value={job.progress_percent}
                        max="100"
                      >
                      </progress>
                    <% end %>
                  </td>
                  <td class="px-4 py-3 text-sm text-right font-mono text-success">
                    {job.items_imported}
                  </td>
                  <td class="px-4 py-3 text-sm text-right font-mono text-error">
                    {job.items_failed}
                  </td>
                  <td class="px-4 py-3 font-mono text-xs text-base-content/60">
                    {Formatting.format_datetime(job.inserted_at)}
                  </td>
                </tr>
              </tbody>
            </table>

            <%= if @loading do %>
              <div class="px-4 py-6 text-center text-sm text-base-content/60">
                <svg
                  class="animate-spin h-5 w-5 mx-auto text-base-content/50"
                  fill="none"
                  viewBox="0 0 24 24"
                >
                  <circle
                    class="opacity-25"
                    cx="12"
                    cy="12"
                    r="10"
                    stroke="currentColor"
                    stroke-width="4"
                  />
                  <path
                    class="opacity-75"
                    fill="currentColor"
                    d="M4 12a8 8 0 018-8V0C5.373 0 0 5.373 0 12h4zm2 5.291A7.962 7.962 0 014 12H0c0 3.042 1.135 5.824 3 7.938l3-2.647z"
                  />
                </svg>
              </div>
            <% end %>

            <%= if @total_count == 0 do %>
              <div class="flex flex-col items-center justify-center h-64 text-base-content/50">
                <.icon name="hero-arrow-down-tray" class="size-12 mb-3 opacity-50" />
                <p class="text-sm">No import jobs found</p>
              </div>
            <% end %>
          </div>

          <%!-- Pagination --%>
          <div class="px-4 py-3 border-t border-neutral flex flex-wrap items-center justify-end gap-x-3 gap-y-2 bg-base-100">
            <span class="text-sm text-base-content/60 hidden sm:inline">
              Viewing {(@page - 1) * @per_page + 1}–{min(@page * @per_page, @total_count)} of {@total_count} jobs
            </span>
            <span class="text-sm text-base-content/60 sm:hidden">
              {(@page - 1) * @per_page + 1}–{min(@page * @per_page, @total_count)} / {@total_count}
            </span>

            <div class="flex items-center gap-1">
              <button
                type="button"
                phx-click="prev_page"
                disabled={@page == 1}
                class="px-3 py-1.5 text-sm font-medium text-base-content bg-base-200 hover:bg-base-300 rounded-l-full disabled:opacity-50 disabled:cursor-not-allowed"
              >
                Previous
              </button>
              <button
                type="button"
                phx-click="next_page"
                disabled={@page >= @total_pages}
                class="px-3 py-1.5 text-sm font-medium text-base-content bg-base-200 hover:bg-base-300 rounded-r-full disabled:opacity-50 disabled:cursor-not-allowed"
              >
                Next
              </button>
            </div>
          </div>
        </div>

        <%!-- Detail Pane --%>
        <%= if @selected_job do %>
          <DetailPane.detail_pane
            id="import-job-detail-pane"
            title={"#{String.capitalize(@selected_job.connector)}: #{@selected_job.stream}"}
            breadcrumbs={[{"Import Jobs", ~p"/imports"}]}
            expanded={@detail_expanded}
            on_toggle_expand="toggle_detail_expand"
          >
            <:actions>
              <button
                phx-click="refresh"
                class="btn btn-ghost btn-sm"
                title="Refresh job status"
              >
                <.icon name="hero-arrow-path" class="size-4" />
              </button>
            </:actions>
            <:footer>
              <%= cond do %>
                <% not @can_manage_imports -> %>
                  <%= nil %>
                <% @selected_job.status == :running -> %>
                  <div class="flex justify-end gap-2">
                    <button
                      phx-click="cancel"
                      data-confirm="Are you sure you want to cancel this import? This action cannot be undone."
                      class="btn btn-error btn-outline btn-sm"
                    >
                      Cancel
                    </button>
                    <button phx-click="pause" class="btn btn-warning btn-sm">
                      <.icon name="hero-pause" class="size-4" /> Pause
                    </button>
                  </div>
                <% @selected_job.status == :paused -> %>
                  <div class="flex justify-end gap-2">
                    <button
                      phx-click="cancel"
                      data-confirm="Are you sure you want to cancel this import? This action cannot be undone."
                      class="btn btn-error btn-outline btn-sm"
                    >
                      Cancel
                    </button>
                    <button phx-click="resume" class="btn btn-success btn-sm">
                      <.icon name="hero-play" class="size-4" /> Resume
                    </button>
                  </div>
                <% @selected_job.status in [:pending, :failed] -> %>
                  <div class="flex justify-end gap-2">
                    <button
                      phx-click="cancel"
                      data-confirm="Are you sure you want to cancel this import?"
                      class="btn btn-error btn-outline btn-sm"
                    >
                      Cancel
                    </button>
                    <button phx-click="resume" class="btn btn-primary btn-sm">
                      <.icon name="hero-arrow-path" class="size-4" /> Retry
                    </button>
                  </div>
                <% true -> %>
                  <%= nil %>
              <% end %>
            </:footer>
            <.job_detail_content job={@selected_job} can_manage_imports={@can_manage_imports} />
          </DetailPane.detail_pane>
        <% end %>
      </div>
    </div>
    """
  end

  # ============================================================================
  # Job Detail Content Component
  # ============================================================================

  attr(:job, :map, required: true)
  attr(:can_manage_imports, :boolean, required: true)

  defp job_detail_content(assigns) do
    ~H"""
    <div class="space-y-6">
      <%!-- Header --%>
      <div class="px-6 pt-6 pb-4 border-b border-neutral">
        <div class="flex items-start justify-between gap-3">
          <div>
            <div class="flex items-center gap-3">
              <h2 class="text-lg font-semibold text-base-content">
                {String.capitalize(@job.connector)}: {@job.stream}
              </h2>
              <Badge.badge variant={status_variant(@job.status)} size="sm">
                {status_label(@job.status)}
              </Badge.badge>
              <Badge.badge :if={dry_run_job?(@job)} variant="info" size="sm">
                Dry run
              </Badge.badge>
            </div>
            <p class="text-sm text-base-content/60 mt-1">
              {job_type_label(@job)}
              <span class="mx-1">&middot;</span>
              Created {Formatting.format_datetime(@job.inserted_at)}
            </p>
          </div>
          <%= if @job.status == :scheduled and @can_manage_imports do %>
            <button
              phx-click="cancel"
              data-confirm="Cancel this scheduled import? It will no longer run automatically."
              class="btn btn-error btn-sm flex-shrink-0"
            >
              Cancel Schedule
            </button>
          <% end %>
        </div>
      </div>

      <div class="px-6 pb-6 space-y-6">
        <%!-- Schedule Info (for scheduled jobs awaiting next run) --%>
        <%= if @job.status == :scheduled and @job.next_run_at do %>
          <div class="bg-base-200 rounded-lg p-4">
            <div class="flex items-center gap-2 text-sm">
              <.icon name="hero-clock" class="size-4 text-base-content/60" />
              <span class="text-base-content/70">Next run:</span>
              <span class="text-base-content font-medium">
                {Formatting.format_datetime(@job.next_run_at)}
              </span>
            </div>
          </div>
        <% end %>

        <%!-- Progress Bar (for running/pending jobs) --%>
        <%= if @job.status in [:running, :pending] do %>
          <div class="bg-base-200 rounded-lg p-4">
            <div class="flex justify-between text-sm mb-2">
              <span class="text-base-content/70">Progress</span>
              <span class="text-base-content font-medium">
                <%= cond do %>
                  <% @job.progress_percent && Decimal.gt?(@job.progress_percent, Decimal.new(0)) -> %>
                    {format_percent(@job.progress_percent)}%
                  <% (@job.items_imported + @job.items_failed + @job.items_skipped) > 0 -> %>
                    {Formatting.format_number(@job.items_imported + @job.items_failed + @job.items_skipped)} items processed
                  <% true -> %>
                    Starting...
                <% end %>
              </span>
            </div>
            <progress
              class={[
                "progress w-full",
                if(@job.progress_percent, do: "progress-primary", else: "progress-primary animate-pulse")
              ]}
              value={@job.progress_percent || 0}
              max="100"
            >
            </progress>
          </div>
        <% end %>

        <%!-- Error Display --%>
        <%= if @job.last_error do %>
          <div class="alert alert-error">
            <.icon name="hero-exclamation-triangle" class="size-5" />
            <div class="flex-1">
              <h4 class="font-semibold">Import Error</h4>
              <p class="text-sm mt-1">{@job.last_error}</p>
              <%= if @job.error_count > 1 do %>
                <p class="text-xs mt-2 opacity-70">
                  This error has occurred {@job.error_count} time(s)
                </p>
              <% end %>
            </div>
          </div>
        <% end %>

        <%!-- Stats Grid --%>
        <div class="grid grid-cols-2 gap-4">
          <div class="bg-base-200 rounded-lg p-4">
            <p class="text-xs text-base-content/60 mb-1">Imported</p>
            <p class="text-xl font-semibold text-success font-mono">{@job.items_imported}</p>
          </div>

          <div class="bg-base-200 rounded-lg p-4">
            <p class="text-xs text-base-content/60 mb-1">Failed</p>
            <.link
              id="import-job-items-failed-link"
              navigate={~p"/inbox?type=errors&status=open&import_job_id=#{@job.id}"}
              class="text-xl font-semibold text-error font-mono hover:underline"
              title="View failed items in Inbox"
            >
              {@job.items_failed}
            </.link>
          </div>

          <div class="bg-base-200 rounded-lg p-4">
            <p class="text-xs text-base-content/60 mb-1">Skipped</p>
            <p class="text-xl font-semibold text-warning font-mono">{@job.items_skipped}</p>
          </div>

          <div class="bg-base-200 rounded-lg p-4">
            <p class="text-xs text-base-content/60 mb-1">Total</p>
            <p class="text-xl font-semibold text-base-content font-mono">
              <%= cond do %>
                <% @job.total_items -> %>
                  {Formatting.format_number(@job.total_items)}
                <% (@job.items_imported + @job.items_failed + @job.items_skipped) > 0 -> %>
                  {Formatting.format_number(@job.items_imported + @job.items_failed + @job.items_skipped)}
                <% true -> %>
                  <span class="text-base-content/40">&mdash;</span>
              <% end %>
            </p>
          </div>
        </div>

        <%!-- View Records Links --%>
        <%= if @job.items_imported > 0 and not dry_run_job?(@job) do %>
          <% routes = stream_to_routes(@job.stream) %>
          <%= if routes != [] do %>
            <div class="flex flex-wrap gap-2">
              <%= for {label, path} <- routes do %>
                <.link
                  navigate={"#{path}?import_job_id=#{@job.id}"}
                  class="btn btn-outline btn-sm gap-1.5"
                >
                  <.icon name="hero-arrow-top-right-on-square" class="size-3.5" />
                  {label}
                </.link>
              <% end %>
            </div>
          <% end %>
        <% end %>

        <% preview = connector_response_preview(@job) %>
        <%= if preview != [] do %>
          <div>
            <div class="mb-3 flex items-start justify-between gap-3">
              <div>
                <h3 class="text-sm font-medium text-base-content/60">
                  {if dry_run_job?(@job), do: "Dry-run Preview", else: "Connector Response Preview"}
                </h3>
                <p class="mt-1 text-xs text-base-content/60">
                  <%= if dry_run_job?(@job) do %>
                    These rows were observed during dry-run and were not written to Backfill.
                  <% else %>
                    These rows summarize the connector response for this import job.
                  <% end %>
                </p>
              </div>
              <Badge.badge :if={connector_response_preview_truncated?(@job)} variant="warning" size="sm">
                First 25
              </Badge.badge>
            </div>
            <div class="overflow-hidden rounded-lg border border-neutral">
              <table class="w-full text-sm">
                <thead class="bg-base-200 text-left text-xs font-medium uppercase text-base-content/60">
                  <tr>
                    <th class="px-3 py-2">Document</th>
                    <th class="px-3 py-2">Description</th>
                    <th class="px-3 py-2 text-right">Amount</th>
                    <th class="px-3 py-2">Status</th>
                  </tr>
                </thead>
                <tbody class="divide-y divide-neutral">
                  <tr :for={row <- preview}>
                    <td class="px-3 py-2 align-top">
                      <div class="font-medium text-base-content">{preview_document_label(row)}</div>
                      <div :if={preview_source(row)} class="mt-1 font-mono text-[11px] text-base-content/50">
                        {preview_source(row)}
                      </div>
                    </td>
                    <td class="px-3 py-2 align-top">
                      <div class="text-base-content">{preview_description(row)}</div>
                      <div class="mt-1 text-xs text-base-content/50">
                        {preview_secondary(row)}
                      </div>
                    </td>
                    <td class="px-3 py-2 text-right align-top font-mono text-base-content">
                      {preview_amount(row)}
                    </td>
                    <td class="px-3 py-2 align-top">
                      <Badge.badge variant={preview_status_variant(row)} size="sm">
                        {preview_status_label(row)}
                      </Badge.badge>
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>
          </div>
        <% end %>

        <%!-- Timing Breakdown --%>
        <%= if show_timing?(@job) do %>
          <% {timing_rows, total_ms} = timing_breakdown(@job) %>
          <div>
            <h3 class="text-sm font-medium text-base-content/60 mb-3">Timing</h3>
            <div class="space-y-3">
              <%= for {label, ms, percent} <- timing_rows do %>
                <div>
                  <div class="flex items-center justify-between text-sm">
                    <span class="text-base-content/70">{label}</span>
                    <span class="font-medium">{format_duration_ms(ms)}</span>
                  </div>
                  <div class="mt-1 h-2 w-full bg-base-200 rounded">
                    <div class="h-2 bg-primary rounded" style={"width: #{percent}%"} />
                  </div>
                </div>
              <% end %>
            </div>
            <div class="mt-4 grid grid-cols-2 gap-4 text-sm">
              <div>
                <p class="text-base-content/60">Total Elapsed</p>
                <p class="font-medium">{format_duration_ms(total_elapsed_ms(@job))}</p>
              </div>
              <div>
                <p class="text-base-content/60">Sum of Phases</p>
                <p class="font-medium">{format_duration_ms(total_ms)}</p>
              </div>
            </div>
          </div>
        <% end %>

        <%!-- Details --%>
        <div>
          <h3 class="text-sm font-medium text-base-content/60 mb-3">Details</h3>
          <dl class="grid grid-cols-2 gap-3 text-sm">
            <div>
              <dt class="text-base-content/50">Connection</dt>
              <dd class="text-base-content">{String.capitalize(@job.connector)} / {@job.connection_id}</dd>
            </div>
            <%= if @job.started_at do %>
              <div>
                <dt class="text-base-content/50">Started</dt>
                <dd class="text-base-content">{Formatting.format_datetime(@job.started_at)}</dd>
              </div>
            <% end %>
            <%= if @job.completed_at do %>
              <div>
                <dt class="text-base-content/50">Completed</dt>
                <dd class="text-base-content">{Formatting.format_datetime(@job.completed_at)}</dd>
              </div>
            <% end %>
            <%= if @job.last_run_at && @job.job_type == :scheduled do %>
              <div>
                <dt class="text-base-content/50">Last Run</dt>
                <dd class="text-base-content">{Formatting.format_datetime(@job.last_run_at)}</dd>
              </div>
            <% end %>
          </dl>
        </div>

      </div>
    </div>
    """
  end
end
