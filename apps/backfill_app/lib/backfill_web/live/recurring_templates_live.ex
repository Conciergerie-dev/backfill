# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.RecurringTemplatesLive do
  @moduledoc """
  LiveView for recurring invoice and vendor bill templates.
  """
  use BackfillWeb, :live_view

  alias Backfill.Domains.Finance
  alias Backfill.Resources.Finance.RecurringTemplate
  alias BackfillWeb.RecurringTemplates.Params, as: RecurringTemplateParams

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Recurring")
      |> assign(:current_page, :recurring_templates)
      |> assign(:templates, [])

    socket =
      if connected?(socket) do
        load_templates(socket)
      else
        socket
      end

    {:ok, socket}
  end

  @impl true
  def handle_event("pause", %{"id" => id}, socket) do
    mutate_template(socket, id, &Finance.pause_recurring_template/2, "Recurring schedule paused")
  end

  def handle_event("resume", %{"id" => id}, socket) do
    mutate_template(
      socket,
      id,
      &Finance.resume_recurring_template/2,
      "Recurring schedule resumed"
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="min-h-screen bg-base-100">
      <div class="mx-auto max-w-7xl px-4 py-6 sm:px-6 lg:px-8">
        <div class="mb-6 flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
          <div>
            <h1 class="text-2xl font-semibold text-base-content">Recurring Templates</h1>
            <p class="mt-1 text-sm text-base-content/60">
              Scheduled invoices and vendor bills
            </p>
          </div>
        </div>

        <section class="rounded-lg border border-base-300 bg-base-100">
          <div class="overflow-x-auto">
            <table class="table">
              <thead>
                <tr>
                  <th>Name</th>
                  <th>Type</th>
                  <th>Amount</th>
                  <th>Schedule</th>
                  <th>Next Run</th>
                  <th>Runs</th>
                  <th>Mode</th>
                  <th>Status</th>
                  <th class="w-28"></th>
                </tr>
              </thead>
              <tbody>
                <tr :if={Enum.empty?(@templates)}>
                  <td colspan="9" class="py-10 text-center text-sm text-base-content/60">
                    No recurring transactions
                  </td>
                </tr>
                <tr :for={template <- @templates} id={"recurring-template-#{template.id}"}>
                  <td>
                    <div class="font-medium">{template.name}</div>
                    <div class="mt-1 text-xs text-base-content/60">
                      {counterparty_label(template)}
                    </div>
                  </td>
                  <td>{entity_label(template.entity_type)}</td>
                  <td>{amount_label(template)}</td>
                  <td>{RecurringTemplateParams.schedule_label(template.schedule)}</td>
                  <td>{format_datetime(template.next_run_at)}</td>
                  <td>{template.occurrence_count}</td>
                  <td>{mode_label(template.mode)}</td>
                  <td>
                    <span class={[
                      "badge",
                      template.active && "badge-success",
                      !template.active && "badge-ghost"
                    ]}>
                      {if template.active, do: "Active", else: "Paused"}
                    </span>
                  </td>
                  <td class="text-right">
                    <button
                      :if={template.active}
                      type="button"
                      class="btn btn-ghost btn-xs"
                      phx-click="pause"
                      phx-value-id={template.id}
                    >
                      Pause
                    </button>
                    <button
                      :if={!template.active}
                      type="button"
                      class="btn btn-ghost btn-xs"
                      phx-click="resume"
                      phx-value-id={template.id}
                    >
                      Resume
                    </button>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </section>
      </div>
    </div>
    """
  end

  defp mutate_template(socket, id, action, success_message) do
    tenant = current_tenant(socket)
    actor = socket.assigns[:actor]

    with {:ok, %RecurringTemplate{} = template} <-
           Finance.get_recurring_template(id, tenant: tenant.id, actor: actor),
         {:ok, _template} <- action.(template, tenant: tenant.id, actor: actor) do
      {:noreply,
       socket
       |> put_flash(:info, success_message)
       |> load_templates()}
    else
      {:error, reason} ->
        {:noreply,
         put_flash(socket, :error, "Could not update template: #{format_error(reason)}")}
    end
  end

  defp load_templates(socket) do
    tenant = current_tenant(socket)

    case Finance.list_recurring_templates(tenant: tenant.id, actor: socket.assigns[:actor]) do
      {:ok, templates} ->
        assign(socket, :templates, Enum.sort_by(templates, &next_run_sort_key/1))

      {:error, _reason} ->
        assign(socket, :templates, [])
    end
  end

  defp next_run_sort_key(%{next_run_at: nil}), do: {1, ~U[9999-12-31 00:00:00Z]}
  defp next_run_sort_key(%{next_run_at: next_run_at}), do: {0, next_run_at}

  defp current_tenant(socket),
    do: socket.assigns[:selected_tenant] || socket.assigns[:current_tenant]

  defp entity_label(:vendor_bill), do: "Vendor Bill"
  defp entity_label("vendor_bill"), do: "Vendor Bill"
  defp entity_label(:invoice), do: "Invoice"
  defp entity_label("invoice"), do: "Invoice"
  defp entity_label(value), do: value

  defp mode_label(:reminder), do: "Reminder"
  defp mode_label(:scheduled), do: "Scheduled"
  defp mode_label(value), do: value |> to_string() |> String.capitalize()

  defp format_datetime(nil), do: "Not scheduled"

  defp format_datetime(%DateTime{} = datetime) do
    Calendar.strftime(datetime, "%b %-d, %Y %-I:%M %p UTC")
  end

  defp format_error(error) do
    Exception.message(error)
  rescue
    _ -> inspect(error)
  end

  defp amount_label(%{payload: %{"total_amount" => amount, "currency" => currency}})
       when is_binary(currency) do
    "#{currency} #{amount}"
  end

  defp amount_label(%{payload: %{"total_amount" => amount}}), do: to_string(amount)
  defp amount_label(_template), do: "—"

  defp counterparty_label(%{payload: payload}) when is_map(payload) do
    payload["customer_name"] || payload["vendor_name"] || payload["customer_id"] ||
      payload["vendor_id"] || "—"
  end

  defp counterparty_label(_template), do: "—"
end
