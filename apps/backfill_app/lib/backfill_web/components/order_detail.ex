# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.OrderDetail do
  @moduledoc "Overview and summary panels for quotes and purchase orders."
  use BackfillWeb, :html

  alias Backfill.Resources.Finance.{PurchaseOrder, Quote}
  alias BackfillWeb.Components.DocumentTable
  import BackfillWeb.Components.StatusBadge
  import BackfillWeb.Helpers.Formatting, only: [format_datetime: 1, format_source: 1]
  import BackfillWeb.Live.Canonical.DocumentFormHelpers, only: [format_date: 1]

  attr(:record, :map, required: true)
  attr(:party, :any, default: nil)
  attr(:line_items, :list, default: [])

  def overview(assigns) do
    fields =
      case assigns.record do
        %Quote{} = quote ->
          [
            title: "Quote",
            party_label: "Customer",
            path: assigns.party && ~p"/customers/#{assigns.party.id}",
            date_label: "Expires",
            date: quote.expires_at
          ]

        %PurchaseOrder{} = po ->
          [
            title: "PO",
            party_label: "Vendor",
            path: assigns.party && ~p"/vendors/#{assigns.party.id}",
            date_label: "Expected",
            date: po.expected_date
          ]
      end

    assigns = assign(assigns, fields)

    ~H"""
    <div class="space-y-6">
      <div class="bg-base-200/30 rounded-lg border border-neutral p-4">
        <h3 class="text-sm font-medium text-base-content mb-4">{@title} Details</h3>
        <dl class="grid grid-cols-2 gap-4 text-sm">
          <div>
            <dt class="text-base-content/60">{@party_label}</dt>
            <dd class="font-medium">
              <%= if @party do %>
                <.link
                  navigate={@path}
                  class="text-sm text-primary hover:underline"
                >
                  {@party.name}
                </.link>
              <% else %>
                -
              <% end %>
            </dd>
          </div>
          <div>
            <dt class="text-base-content/60">Issued</dt>
            <dd class="font-medium">{format_date(@record.issued_at) || "-"}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">{@date_label}</dt>
            <dd class="font-medium">{format_date(@date) || "-"}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">Document Number</dt>
            <dd class="font-medium">{@record.document_number || "-"}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">Currency</dt>
            <dd class="font-medium">{@record.currency}</dd>
          </div>
          <%= if @record.description do %>
            <div class="col-span-2">
              <dt class="text-base-content/60">Description</dt>
              <dd>{@record.description}</dd>
            </div>
          <% end %>
        </dl>

        <.document_addresses document={@record} />
      </div>

      <DocumentTable.line_items lines={@line_items} currency={@record.currency} />
    </div>
    """
  end

  attr(:record, :map, required: true)
  attr(:status, :any, required: true)

  def summary(assigns) do
    {show_approval?, label, date} =
      case assigns.record do
        %Quote{} = quote -> {true, "Accepted", quote.accepted_at}
        %PurchaseOrder{} = po -> {false, "Approved", po.approved_at}
      end

    assigns = assign(assigns, show_approval?: show_approval?, label: label, date: date)

    ~H"""
    <div class="bg-base-200/50 rounded-lg border border-neutral overflow-hidden">
      <div class="px-4 py-3 border-b border-neutral bg-base-200/50">
        <h3 class="text-sm font-medium text-base-content">Summary</h3>
      </div>
      <div class="p-4 space-y-3 text-sm">
        <div class="flex justify-between">
          <span class="text-base-content/60">Status</span>
          <.status_badge status={@status} />
        </div>
        <div :if={@show_approval?} class="flex justify-between">
          <span class="text-base-content/60">Approval</span>
          <.status_badge status={@record.approval_status} />
        </div>
        <div class="flex justify-between">
          <span class="text-base-content/60">Source</span>
          <span>{format_source(@record.source_system)}</span>
        </div>
        <div class="flex justify-between">
          <span class="text-base-content/60">Currency</span>
          <span>{@record.currency}</span>
        </div>
        <%= if @date do %>
          <div class="flex justify-between">
            <span class="text-base-content/60">{@label}</span>
            <span>{format_date(@date)}</span>
          </div>
        <% end %>
        <div class="flex justify-between">
          <span class="text-base-content/60">Created</span>
          <span>{format_datetime(@record.inserted_at)}</span>
        </div>
        <div class="flex justify-between">
          <span class="text-base-content/60">Updated</span>
          <span>{format_datetime(@record.updated_at)}</span>
        </div>
      </div>
    </div>
    """
  end
end
