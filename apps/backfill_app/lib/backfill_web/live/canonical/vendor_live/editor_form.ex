# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.VendorLive.EditorForm do
  @moduledoc false
  use BackfillWeb, :html

  alias BackfillWeb.Components.AddressBook
  alias BackfillWeb.Components.PartyFormFields

  # ============================================================================
  # Vendor Form
  # ============================================================================

  attr(:form, :any, required: true)
  attr(:form_mode, :atom, required: true)
  attr(:tenant, :map, required: true)
  attr(:selected_vendor, :map, default: nil)
  attr(:actor, :any, default: nil)

  def vendor_form(assigns) do
    ~H"""
    <div class="p-4 space-y-6">
      <.form for={@form} id="vendor-form" phx-change="validate" phx-submit="save" class="space-y-6">
        <PartyFormFields.contact_fields kind={:vendor} form={@form} tenant={@tenant} />
        <%!-- Tax Information (1099) --%>
        <div class="bg-base-200/30 rounded-lg border border-neutral p-4">
          <h3 class="text-sm font-medium text-base-content mb-4">Tax Information</h3>
          <div class="space-y-4">
            <div class="flex items-center gap-3">
              <input
                type="checkbox"
                name="vendor[is_1099]"
                id="is_1099"
                value="true"
                checked={@form[:is_1099].value == "true"}
                class="w-4 h-4 text-primary border-neutral rounded focus:ring-2 focus:ring-primary"
              />
              <label for="is_1099" class="text-sm font-medium text-base-content">
                1099 Vendor
              </label>
            </div>
            <p class="text-xs text-base-content/60">
              Check this box if this vendor should receive a 1099 form for tax purposes.
            </p>

            <%= if @form[:is_1099].value == "true" do %>
              <div class="grid grid-cols-2 gap-4 mt-4 pt-4 border-t border-neutral/50">
                <div>
                  <label class="block text-sm font-medium text-base-content/70 mb-1">
                    Tax ID Type
                  </label>
                  <.styled_select
                    name="vendor[tax_id_type]"
                    value={@form[:tax_id_type].value}
                    options={[{"SSN", "ssn"}, {"EIN", "ein"}]}
                    prompt="Select type..."
                  />
                </div>
                <div>
                  <label class="block text-sm font-medium text-base-content/70 mb-1">
                    Tax ID (last 4 digits)
                  </label>
                  <input
                    type="text"
                    name="vendor[tax_id_last4]"
                    value={@form[:tax_id_last4].value}
                    maxlength="4"
                    placeholder="1234"
                    class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
                  />
                </div>
              </div>
            <% end %>
          </div>
        </div>
        <PartyFormFields.initial_fields :if={@form_mode == :new} kind={:vendor} form={@form} />
      </.form>

      <%!-- Addresses (AddressBook for edit) --%>
      <%= if @form_mode == :edit && @selected_vendor do %>
        <.live_component
          module={AddressBook}
          id={"vendor-edit-addresses-#{@selected_vendor.id}"}
          tenant={@tenant}
          actor={@actor}
          addressable_type="vendor"
          addressable_id={@selected_vendor.id}
        />
      <% end %>
    </div>
    """
  end
end
