# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.SettingsLive.ExchangeRatesComponent do
  @moduledoc "Exchange-rate management within admin accounting settings."
  use BackfillWeb, :live_component

  alias Backfill.Domains.Finance
  alias Backfill.Money.Currency

  @impl true
  def update(assigns, socket) do
    socket =
      socket
      |> assign(assigns)
      |> assign(:rate_form, rate_form(assigns.tenant))
      |> assign_new(:rates, fn -> [] end)
      |> stream(:rates, [])

    {:ok, if(connected?(socket), do: load_rates(socket), else: socket)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="accounting-exchange-rates" class="space-y-6">
      <section class="rounded-lg border border-neutral bg-base-100 p-5">
        <h2 class="font-semibold">Exchange rates</h2>
        <p class="mt-1 text-sm text-base-content/60">
          Enter how much one unit of the transaction currency is worth in your accounting currency. Corrections apply to future postings; existing journal entries keep their original rate.
        </p>
        <.form
          for={@rate_form}
          id="exchange-rate-form"
          phx-submit="save_rate"
          phx-target={@myself}
          class="mt-4 grid gap-4 md:grid-cols-3"
        >
          <.input field={@rate_form[:rate_date]} value={@rate_form[:rate_date].value} type="date" label="Rate date" required />
          <.input
            field={@rate_form[:from_currency]} value={@rate_form[:from_currency].value}
            type="select"
            label="Transaction currency"
            options={Currency.options()}
            required
          />
          <.input
            field={@rate_form[:to_currency]} value={@rate_form[:to_currency].value}
            type="select"
            label="Functional currency"
            options={Currency.options()}
            required
          />
          <.input field={@rate_form[:rate]} value={@rate_form[:rate].value} type="number" step="any" min="0" label="Rate" required />
          <.input
            field={@rate_form[:rate_type]} value={@rate_form[:rate_type].value}
            type="select"
            label="Rate type"
            options={[{"Spot", "spot"}, {"Closing", "closing"}, {"Manual adjustment", "manual_adjustment"}]}
          />
          <.input
            field={@rate_form[:supersedes_rate_id]} value={@rate_form[:supersedes_rate_id].value}
            type="select"
            label="Correct existing rate (optional)"
            options={[{"New rate", ""} | Enum.map(@rates, &rate_option/1)]}
          />
          <div class="md:col-span-3">
            <button type="submit" phx-disable-with="Saving..." class="btn btn-primary btn-sm">
              Save exchange rate
            </button>
          </div>
        </.form>
      </section>

      <section class="overflow-hidden rounded-lg border border-neutral bg-base-100">
        <div class="border-b border-neutral px-5 py-3">
          <h2 class="font-semibold">Active exchange rates</h2>
        </div>
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead class="bg-base-200/60 text-left text-xs uppercase text-base-content/60">
              <tr>
                <th class="px-5 py-3">Date</th>
                <th class="px-5 py-3">Currencies</th>
                <th class="px-5 py-3">Rate</th>
                <th class="px-5 py-3">Source</th>
                <th class="px-5 py-3"></th>
              </tr>
            </thead>
            <tbody id="exchange-rates" phx-update="stream">
              <tr :for={{id, rate} <- @streams.rates} class="border-t border-neutral/40" id={id}>
                <td class="px-5 py-3">{rate.rate_date}</td>
                <td class="px-5 py-3 font-mono">{rate.from_currency}/{rate.to_currency}</td>
                <td class="px-5 py-3 font-mono">{rate.rate}</td>
                <td class="px-5 py-3">{rate.source}</td>
                <td class="px-5 py-3 text-right">
                  <button
                    type="button"
                    phx-click="deactivate_rate"
                    phx-target={@myself}
                    phx-value-id={rate.id}
                    data-confirm="Deactivate this exchange rate?"
                    class="text-error hover:underline"
                  >
                    Deactivate
                  </button>
                </td>
              </tr>
              <tr id="exchange-rates-empty" class="hidden only:table-row">
                <td colspan="5" class="px-5 py-8 text-center text-base-content/50">
                  No active exchange rates.
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </section>
    </div>
    """
  end

  @impl true
  def handle_event("save_rate", %{"rate" => params}, socket) do
    tenant_id = socket.assigns.tenant.id
    supersedes_id = blank_to_nil(params["supersedes_rate_id"])

    attrs = %{
      tenant_id: tenant_id,
      rate_date: params["rate_date"],
      from_currency: params["from_currency"],
      to_currency: params["to_currency"],
      rate: params["rate"],
      rate_type: params["rate_type"],
      source: "manual",
      source_reference: "manual:#{Ecto.UUID.generate()}",
      observed_at: DateTime.utc_now(),
      supersedes_rate_id: supersedes_id,
      metadata: %{"entered_via" => "accounting_settings"}
    }

    with :ok <- validate_pair(attrs),
         {:ok, _rate} <-
           Finance.create_exchange_rate(attrs, tenant: tenant_id, actor: socket.assigns[:actor]),
         :ok <- deactivate_superseded(socket, supersedes_id) do
      {:noreply,
       socket
       |> notify(:info, "Exchange rate saved")
       |> assign(:rate_form, rate_form(socket.assigns.tenant))
       |> load_rates()}
    else
      {:error, error} ->
        {:noreply,
         notify(socket, :error, "Exchange rate could not be saved: #{error_message(error)}")}
    end
  end

  def handle_event("deactivate_rate", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.rates, &(&1.id == id)) do
      nil ->
        {:noreply, notify(socket, :error, "Exchange rate was not found")}

      rate ->
        case Finance.deactivate_exchange_rate(rate, %{},
               tenant: socket.assigns.tenant.id,
               actor: socket.assigns[:actor]
             ) do
          {:ok, _rate} ->
            {:noreply, socket |> notify(:info, "Exchange rate deactivated") |> load_rates()}

          {:error, error} ->
            {:noreply,
             notify(
               socket,
               :error,
               "Exchange rate could not be deactivated: #{error_message(error)}"
             )}
        end
    end
  end

  defp notify(socket, kind, message) do
    send(self(), {:put_flash, kind, message})
    socket
  end

  defp load_rates(socket) do
    tenant_id = socket.assigns.tenant.id

    rates =
      Finance.list_exchange_rates!(
        tenant: tenant_id,
        actor: socket.assigns[:actor],
        query: [filter: [active: true], sort: [rate_date: :desc, observed_at: :desc]]
      )

    socket
    |> assign(:rates, rates)
    |> stream(:rates, rates, reset: true)
  end

  defp rate_form(tenant) do
    to_form(
      %{
        "rate_date" => Date.to_iso8601(Date.utc_today()),
        "from_currency" => if(tenant.functional_currency == "EUR", do: "USD", else: "EUR"),
        "to_currency" => tenant.functional_currency,
        "rate" => "",
        "rate_type" => "spot",
        "supersedes_rate_id" => ""
      },
      as: :rate
    )
  end

  defp rate_option(rate) do
    {"#{rate.rate_date} #{rate.from_currency}/#{rate.to_currency} #{rate.rate}", rate.id}
  end

  defp validate_pair(%{from_currency: currency, to_currency: currency}),
    do: {:error, "transaction and functional currencies must differ"}

  defp validate_pair(_attrs), do: :ok

  defp deactivate_superseded(_socket, nil), do: :ok

  defp deactivate_superseded(socket, id) do
    case Enum.find(socket.assigns.rates, &(&1.id == id)) do
      nil ->
        {:error, "the quote being corrected is no longer active"}

      rate ->
        case Finance.deactivate_exchange_rate(rate, %{},
               tenant: socket.assigns.tenant.id,
               actor: socket.assigns[:actor]
             ) do
          {:ok, _rate} -> :ok
          {:error, error} -> {:error, error}
        end
    end
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp error_message(error) when is_binary(error), do: error
  defp error_message(error), do: Exception.message(error)
end
