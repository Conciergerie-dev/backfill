# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.PartyFormFields do
  @moduledoc "Contact, initial billing address and opening balance fields for customer and vendor forms."
  use BackfillWeb, :html
  alias BackfillWeb.Components.AddressBook

  attr(:kind, :atom, required: true, values: [:customer, :vendor])
  attr(:form, :any, required: true)
  attr(:tenant, :map, required: true)

  def contact_fields(assigns) do
    ~H"""
    <div class="bg-base-200/30 rounded-lg border border-neutral p-4">
          <h3 class="text-sm font-medium text-base-content mb-4">Basic Information</h3>
          <div class="grid grid-cols-2 gap-4">
            <div class="col-span-2">
              <label class="block text-sm font-medium text-base-content/70 mb-1">
                Name <span class="text-error">*</span>
              </label>
              <input
                type="text"
                name={"#{@kind}[name]"}
                value={@form[:name].value}
                required
                class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
              />
            </div>

            <div :if={@kind == :customer} class="col-span-2">
              <label class="block text-sm font-medium text-base-content/70 mb-1">
                Company Name
              </label>
              <input
                type="text"
                name={"#{@kind}[company_name]"}
                value={@form[:company_name].value}
                class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
              />
            </div>

            <div>
              <label class="block text-sm font-medium text-base-content/70 mb-1">
                Email
              </label>
              <input
                type="email"
                name={"#{@kind}[email]"}
                value={@form[:email].value}
                class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
              />
            </div>

            <div>
              <label class="block text-sm font-medium text-base-content/70 mb-1">
                Phone
              </label>
              <input
                type="tel"
                name={"#{@kind}[phone]"}
                value={@form[:phone].value}
                class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
              />
            </div>

            <div>
              <label class="block text-sm font-medium text-base-content/70 mb-1">
                Currency
              </label>
              <.styled_select
                name={"#{@kind}[currency]"}
                value={@form[:currency].value}
                options={BackfillWeb.Live.Canonical.DocumentFormHelpers.currency_options(assigns, @form[:currency].value)}
                prompt="Select currency..."
              />
            </div>

            <div :if={@kind == :customer}>
              <label class="block text-sm font-medium text-base-content/70 mb-1">
                Tax Exempt
              </label>
              <.styled_select
                name={"#{@kind}[tax_exempt]"}
                value={@form[:tax_exempt].value}
                options={[{"Exempt", "exempt"}, {"Reverse Charge", "reverse"}]}
                prompt="Not Exempt"
              />
            </div>
          </div>
        </div>
    """
  end

  attr(:kind, :atom, required: true, values: [:customer, :vendor])
  attr(:form, :any, required: true)

  def initial_fields(assigns) do
    fields =
      case assigns.kind do
        :customer ->
          [
            prefix: "billing",
            address_title: "Billing Address",
            attention_placeholder: "e.g., Accounts Payable",
            address_help:
              "Saved as the default billing address. You can add shipping and other addresses after saving.",
            balance_help: "Positive = amount owed to you. Negative = credit balance."
          ]

        :vendor ->
          [
            prefix: "address",
            address_title: "Address",
            attention_placeholder: "e.g., Accounts Receivable",
            address_help:
              "Saved as the default billing address. You can add remit-to, shipping, and other addresses after saving.",
            balance_help: "Positive = amount you owe. Negative = credit with vendor."
          ]
      end

    assigns = assign(assigns, fields)

    assigns =
      assign(
        assigns,
        :state_options,
        AddressBook.state_options(assigns.form["#{assigns.prefix}_country"].value)
      )

    ~H"""
    <div class="bg-base-200/30 rounded-lg border border-neutral p-4">
      <h3 class="text-sm font-medium text-base-content mb-1">{@address_title}</h3>
      <p class="text-xs text-base-content/50 mb-4">
        {@address_help}
      </p>
      <div class="grid grid-cols-2 gap-4">
        <div>
          <label class="block text-sm font-medium text-base-content/70 mb-1">Addressee</label>
          <input
            type="text"
            name={"#{@kind}[#{@prefix}_addressee]"}
            value={@form["#{@prefix}_addressee"].value}
            placeholder="Printed on the address"
            class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
          />
        </div>
        <div>
          <label class="block text-sm font-medium text-base-content/70 mb-1">Attention</label>
          <input
            type="text"
            name={"#{@kind}[#{@prefix}_attention]"}
            value={@form["#{@prefix}_attention"].value}
            placeholder={@attention_placeholder}
            class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
          />
        </div>
        <div class="col-span-2">
          <label class="block text-sm font-medium text-base-content/70 mb-1">Street Address</label>
          <input
            type="text"
            name={"#{@kind}[#{@prefix}_line1]"}
            value={@form["#{@prefix}_line1"].value}
            class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
          />
        </div>
        <div>
          <label class="block text-sm font-medium text-base-content/70 mb-1">Line 2</label>
          <input
            type="text"
            name={"#{@kind}[#{@prefix}_line2]"}
            value={@form["#{@prefix}_line2"].value}
            placeholder="Suite, unit, floor..."
            class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
          />
        </div>
        <div>
          <label class="block text-sm font-medium text-base-content/70 mb-1">Line 3</label>
          <input
            type="text"
            name={"#{@kind}[#{@prefix}_line3]"}
            value={@form["#{@prefix}_line3"].value}
            placeholder="Building, etc."
            class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
          />
        </div>
        <div class="col-span-2">
          <.styled_select
            name={"#{@kind}[#{@prefix}_country]"}
            value={@form["#{@prefix}_country"].value}
            options={AddressBook.country_options()}
            prompt="Select country..."
            label="Country"
          />
        </div>
        <div>
          <label class="block text-sm font-medium text-base-content/70 mb-1">City</label>
          <input
            type="text"
            name={"#{@kind}[#{@prefix}_city]"}
            value={@form["#{@prefix}_city"].value}
            class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
          />
        </div>
        <div>
          <%= if @state_options do %>
            <.styled_select
              name={"#{@kind}[#{@prefix}_state]"}
              value={@form["#{@prefix}_state"].value}
              options={@state_options}
              prompt="Select..."
              label="State/Region"
            />
          <% else %>
            <label class="block text-sm font-medium text-base-content/70 mb-1">State/Region</label>
            <input
              type="text"
              name={"#{@kind}[#{@prefix}_state]"}
              value={@form["#{@prefix}_state"].value}
              class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
            />
          <% end %>
        </div>
        <div>
          <label class="block text-sm font-medium text-base-content/70 mb-1">Postal Code</label>
          <input
            type="text"
            name={"#{@kind}[#{@prefix}_postal_code]"}
            value={@form["#{@prefix}_postal_code"].value}
            class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
          />
        </div>
        <div class="col-span-2">
          <label class="block text-sm font-medium text-base-content/70 mb-1">Phone</label>
          <input
            type="tel"
            name={"#{@kind}[#{@prefix}_phone]"}
            value={@form["#{@prefix}_phone"].value}
            class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
          />
        </div>
        <div :if={@kind == :customer} class="col-span-2">
          <label class="flex items-center gap-2 text-sm text-base-content/70">
            <input
              type="checkbox"
              name={"#{@kind}[#{@prefix}_is_residential]"}
              value="true"
              checked={@form["#{@prefix}_is_residential"].value in ["true", true]}
              class="w-4 h-4 text-primary border-neutral rounded focus:ring-2 focus:ring-primary"
            />
            Residential address
          </label>
        </div>
      </div>
    </div>

    <div class="bg-base-200/30 rounded-lg border border-neutral p-4">
      <h3 class="text-sm font-medium text-base-content mb-4">Opening Balance</h3>
      <div class="grid grid-cols-2 gap-4">
        <div>
          <label class="block text-sm font-medium text-base-content/70 mb-1">
            Amount
          </label>
          <input
            type="number"
            step="0.01"
            name={"#{@kind}[opening_balance]"}
            value={@form[:opening_balance].value}
            placeholder="0.00"
            class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
          />
        </div>
        <div>
          <label class="block text-sm font-medium text-base-content/70 mb-1">
            As of Date
          </label>
          <input
            type="date"
            name={"#{@kind}[opening_balance_date]"}
            value={@form[:opening_balance_date].value}
            class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
          />
        </div>
      </div>
      <p class="text-xs text-base-content/50 mt-2">
        {@balance_help}
      </p>
    </div>
    """
  end
end
