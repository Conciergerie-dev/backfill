# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.ListPage.DetailPaneFooter do
  @moduledoc """
  Reusable footer component for DetailPane form submission.

  Renders a standard Cancel / Save / Save & Close button group.
  Submit buttons use `name="save_action"` with `value="save"` or `value="save_and_close"`.
  Both use `type="submit" form={@form_id}` to submit the form from outside it.
  """
  use Phoenix.Component

  attr(:form_id, :string, required: true, doc: "Matches the id on the <.form> element")
  attr(:submitting, :boolean, default: false, doc: "Disables buttons, shows 'Saving...'")

  attr(:cancel_event, :string,
    default: nil,
    doc: "phx-click event for Cancel (used if cancel_path is nil)"
  )

  attr(:cancel_path, :string, default: nil, doc: "Navigate path for Cancel button")
  attr(:save_label, :string, default: "Save", doc: "Text for stay-open button")

  attr(:save_close_label, :string,
    default: "Save & Close",
    doc: "Text for primary close button"
  )

  attr(:show_save, :boolean, default: true, doc: "Show the stay-open Save button")

  def detail_pane_footer(assigns) do
    ~H"""
    <div class="flex items-center justify-end gap-2">
      <%= if @cancel_path do %>
        <.link navigate={@cancel_path} class="btn btn-ghost btn-sm">
          Cancel
        </.link>
      <% else %>
        <button type="button" phx-click={@cancel_event || "cancel_form"} class="btn btn-ghost btn-sm">
          Cancel
        </button>
      <% end %>

      <%= if @show_save do %>
        <button
          type="submit"
          form={@form_id}
          name="save_action"
          value="save"
          disabled={@submitting}
          class="btn btn-ghost btn-sm"
        >
          {if @submitting, do: "Saving...", else: @save_label}
        </button>
      <% end %>

      <button
        type="submit"
        form={@form_id}
        name="save_action"
        value="save_and_close"
        disabled={@submitting}
        class="btn btn-primary btn-sm"
      >
        {if @submitting, do: "Saving...", else: @save_close_label}
      </button>
    </div>
    """
  end
end
