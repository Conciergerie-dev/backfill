# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.CustomerLive.EditorForm do
  @moduledoc false
  use BackfillWeb, :html

  alias BackfillWeb.Components.AddressBook
  alias BackfillWeb.Components.PartyFormFields

  # ============================================================================
  # Customer Form
  # ============================================================================

  attr(:form, :any, required: true)
  attr(:form_mode, :atom, required: true)
  attr(:tenant, :map, required: true)
  attr(:selected_customer, :map, default: nil)
  attr(:actor, :any, default: nil)

  def customer_form(assigns) do
    ~H"""
    <div class="p-4 space-y-6">
      <.form for={@form} id="customer-form" phx-change="validate" phx-submit="save" class="space-y-6">
        <PartyFormFields.contact_fields kind={:customer} form={@form} tenant={@tenant} />
        <PartyFormFields.initial_fields :if={@form_mode == :new} kind={:customer} form={@form} />
      </.form>

      <%!-- Addresses (AddressBook for edit) --%>
      <%= if @form_mode == :edit && @selected_customer do %>
        <.live_component
          module={AddressBook}
          id={"customer-edit-addresses-#{@selected_customer.id}"}
          tenant={@tenant}
          actor={@actor}
          addressable_type="customer"
          addressable_id={@selected_customer.id}
        />
      <% end %>
    </div>
    """
  end
end
