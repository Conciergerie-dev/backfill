# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Extensions.PaymentLinksComponents do
  @moduledoc """
  Built-in invoice payment link components.
  """
  use Phoenix.Component

  alias Backfill.Extensions.PaymentLinks
  alias Backfill.Money.Currency
  alias Backfill.Permissions
  alias BackfillWeb.Helpers.Formatting

  @doc """
  Payment tab content showing payment link details and status.
  """
  attr(:record, :map, required: true)
  attr(:tenant, :map, required: true)
  attr(:actor, :map, required: true)

  def payment_tab(assigns) do
    payment_link =
      case PaymentLinks.get_payment_link(assigns.tenant.id, assigns.record.id,
             actor: assigns.actor
           ) do
        {:ok, link} -> link
        _ -> nil
      end

    assigns =
      assigns
      |> assign(:payment_link, payment_link)
      |> assign(:can_write?, Permissions.has_permission?(assigns.actor, "finance:write"))

    ~H"""
    <div class="space-y-6">
      <%= if @payment_link do %>
        <.payment_link_details
          payment_link={@payment_link}
          invoice={@record}
          can_write?={@can_write?}
        />
      <% else %>
        <.no_payment_link invoice={@record} can_write?={@can_write?} />
      <% end %>
    </div>
    """
  end

  @doc """
  Payment status panel for right rail.
  """
  attr(:record, :map, required: true)
  attr(:tenant, :map, required: true)
  attr(:actor, :map, required: true)

  def payment_status_panel(assigns) do
    payment_link =
      case PaymentLinks.get_payment_link(assigns.tenant.id, assigns.record.id,
             actor: assigns.actor
           ) do
        {:ok, link} -> link
        _ -> nil
      end

    assigns = assign(assigns, :payment_link, payment_link)

    ~H"""
    <div class="space-y-3 text-sm">
      <div class="flex items-center justify-between">
        <span class="text-base-content/60">Payment Status</span>
        <.payment_badge status={payment_status(@payment_link, @record)} />
      </div>

      <%= if @payment_link && @payment_link.status == "paid" do %>
        <div class="flex items-center justify-between">
          <span class="text-base-content/60">Paid At</span>
          <span class="font-medium">{format_datetime(@payment_link.paid_at)}</span>
        </div>
      <% end %>

      <%= if @payment_link && @payment_link.status == "active" && Map.get(@payment_link, :link_type) != "stripe_hosted" do %>
        <div class="flex items-center justify-between">
          <span class="text-base-content/60">Expires</span>
          <span class="font-medium">{format_datetime(@payment_link.expires_at)}</span>
        </div>
      <% end %>
    </div>
    """
  end

  # Private components

  defp payment_link_details(assigns) do
    assigns =
      Map.put(
        assigns,
        :is_stripe_hosted,
        Map.get(assigns.payment_link, :link_type) == "stripe_hosted"
      )

    ~H"""
    <div class="space-y-4">
      <%!-- Action bar + status --%>
      <div class="flex items-center justify-between">
        <div class="flex items-center gap-2">
          <%= if @payment_link.status == "active" do %>
            <button
              type="button"
              data-copy={@payment_link.url}
              class="btn btn-primary btn-sm gap-1.5"
            >
              <span class="hero-document-duplicate size-4" /> Copy Link
            </button>
            <button
              :if={@can_write?}
              type="button"
              phx-click="payment_link_send_email"
              class="btn btn-ghost btn-sm gap-1.5"
            >
              <span class="hero-envelope size-4" /> Send
            </button>
            <%= if not @is_stripe_hosted do %>
              <button
                :if={@can_write?}
                type="button"
                phx-click="payment_link_cancel"
                data-confirm="Are you sure you want to cancel this invoice link?"
                class="btn btn-ghost btn-sm text-error hover:bg-error/10"
              >
                Cancel Link
              </button>
            <% end %>
          <% end %>
        </div>

        <div class="flex items-center gap-2 text-sm">
          <.payment_badge status={@payment_link.status} />
          <%= if @payment_link.status == "active" && @payment_link.expires_at && not @is_stripe_hosted do %>
            <span class="text-base-content/50">
              Expires {format_datetime(@payment_link.expires_at)}
            </span>
          <% end %>
          <%= if @payment_link.status == "paid" && @payment_link.paid_at do %>
            <span class="text-base-content/50">
              {format_datetime(@payment_link.paid_at)}
            </span>
          <% end %>
        </div>
      </div>

      <%!-- Invoice preview --%>
      <%= if @payment_link.status in ["active", "paid"] do %>
        <%= if @is_stripe_hosted do %>
          <div class="border border-neutral rounded-lg overflow-hidden bg-base-200/30 p-6">
            <div class="flex items-center gap-3 mb-3">
              <span class="hero-arrow-top-right-on-square size-5 text-primary" />
              <span class="font-medium text-base-content">This invoice is hosted by Stripe</span>
            </div>
            <p class="text-sm text-base-content/60 mb-4">
              Payments are processed directly through Stripe's hosted invoice page.
              Check the Stripe invoice for its latest payment status.
            </p>
            <a
              href={@payment_link.url}
              target="_blank"
              rel="noopener noreferrer"
              class="btn btn-outline btn-sm gap-1.5"
            >
              <span class="hero-arrow-top-right-on-square size-4" /> Open in Stripe
            </a>
          </div>
        <% else %>
          <div class="border border-neutral rounded-lg overflow-hidden bg-gray-50">
            <iframe
              src={@payment_link.url}
              class="w-full border-0"
              style="height: 600px; pointer-events: none;"
              title="Invoice preview"
              sandbox="allow-same-origin"
              loading="lazy"
            />
          </div>
        <% end %>
      <% end %>

      <%!-- Inactive states: expired / cancelled --%>
      <%= if @payment_link.status == "expired" do %>
        <div class="text-center py-8">
          <span class="hero-clock size-10 text-warning/50 mx-auto block" />
          <p class="mt-3 text-sm text-base-content/60">
            This invoice link has expired.
          </p>
          <button
            :if={@can_write?}
            type="button"
            phx-click="payment_link_generate"
            class="btn btn-primary btn-sm mt-4"
          >
            Generate New Link
          </button>
        </div>
      <% end %>

      <%= if @payment_link.status == "cancelled" do %>
        <div class="text-center py-8">
          <span class="hero-x-circle size-10 text-base-content/30 mx-auto block" />
          <p class="mt-3 text-sm text-base-content/60">
            This invoice link was cancelled.
          </p>
          <button
            :if={@can_write?}
            type="button"
            phx-click="payment_link_generate"
            class="btn btn-primary btn-sm mt-4"
          >
            Generate New Link
          </button>
        </div>
      <% end %>

      <%!-- Payment details (if paid) --%>
      <%= if @payment_link.status == "paid" do %>
        <div class="flex items-center gap-4 text-sm text-base-content/70">
          <%= if @payment_link.amount_received do %>
            <span>
              Received:
              <span class="font-medium text-base-content">
                {format_amount(
                  @payment_link.amount_received,
                  @payment_link.currency || @invoice.currency
                )}
              </span>
            </span>
          <% end %>
          <%= if @payment_link.stripe_payment_intent_id do %>
            <span class="font-mono text-xs">
              {String.slice(@payment_link.stripe_payment_intent_id, 0, 20)}...
            </span>
          <% end %>
        </div>
      <% end %>
    </div>
    """
  end

  defp no_payment_link(assigns) do
    ~H"""
    <div class="text-center py-12">
      <span class="hero-link size-12 text-base-content/30 mx-auto block" />
      <h3 class="mt-4 text-lg font-medium text-base-content">No Invoice Link</h3>
      <p class="mt-2 text-sm text-base-content/60">
        Generate a shareable invoice page to collect payment from your customer.
      </p>
      <%= if to_string(Map.get(@invoice, :approval_status)) == "approved" and to_string(Map.get(@invoice, :payment_status)) in ["unpaid", "partially_paid"] do %>
        <button
          :if={@can_write?}
          type="button"
          phx-click="payment_link_generate"
          class="btn btn-primary btn-sm mt-4"
        >
          Generate Invoice Link
        </button>
      <% end %>
    </div>
    """
  end

  defp payment_badge(assigns) do
    {bg, text, label} =
      case assigns.status do
        "paid" -> {"bg-success/20", "text-success", "Paid"}
        "active" -> {"bg-info/20", "text-info", "Pending"}
        "expired" -> {"bg-warning/20", "text-warning", "Expired"}
        "cancelled" -> {"bg-base-300", "text-base-content/70", "Cancelled"}
        _ -> {"bg-base-300", "text-base-content/70", "Unpaid"}
      end

    assigns =
      assigns
      |> Map.put(:bg, bg)
      |> Map.put(:text, text)
      |> Map.put(:label, label)

    ~H"""
    <span class={["px-2 py-0.5 text-xs font-medium rounded-full", @bg, @text]}>
      {@label}
    </span>
    """
  end

  # Helpers

  defp payment_status(nil, record) do
    if to_string(Map.get(record, :payment_status)) == "paid", do: "paid", else: "unpaid"
  end

  defp payment_status(payment_link, _record), do: payment_link.status

  defp format_datetime(nil), do: "-"

  defp format_datetime(%DateTime{} = dt) do
    Calendar.strftime(dt, "%b %d, %Y %I:%M %p")
  end

  defp format_datetime(str) when is_binary(str) do
    case DateTime.from_iso8601(str) do
      {:ok, dt, _} -> format_datetime(dt)
      _ -> str
    end
  end

  defp format_datetime(_), do: "-"

  defp format_amount(nil, _), do: "-"

  defp format_amount(amount, currency) when is_integer(amount) do
    case Currency.minor_units_to_major(amount, currency) do
      {:ok, decimal_amount} -> Formatting.format_currency(decimal_amount, currency)
      {:error, _error} -> "Unknown currency"
    end
  end

  defp format_amount(amount, currency) do
    Formatting.format_currency(ensure_decimal(amount), currency)
  end

  defp ensure_decimal(%Decimal{} = d), do: d
  defp ensure_decimal(num) when is_number(num), do: Decimal.new(num)
  defp ensure_decimal(str) when is_binary(str), do: Decimal.new(str)
  defp ensure_decimal(_), do: Decimal.new(0)
end
