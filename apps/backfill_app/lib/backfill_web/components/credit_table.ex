# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.CreditTable do
  @moduledoc "List cells shared by customer and vendor credits."
  use Phoenix.Component

  import BackfillWeb.Components.StatusBadge
  alias Backfill.Finance.CreditList
  alias BackfillWeb.Components.DocumentTable
  alias BackfillWeb.Helpers.Formatting

  attr(:credit, :map, required: true)
  attr(:visible_columns, :list, required: true)
  attr(:date, :any, required: true)
  attr(:party_name, :string, required: true)

  def cells(assigns) do
    ~H"""
    <td
      :for={column <- @visible_columns}
      class={["px-4 py-3 text-sm", column in ["amount_remaining", "total_amount"] && "text-right"]}
    >
      <%= case column do %>
        <% date when date in ["issued_at", "document_date", "credit_date"] -> %>
          <span>{Formatting.format_date(@date, nil_placeholder: "-")}</span>
        <% party when party in ["customer", "vendor"] -> %>
          <span class="truncate max-w-[200px] block">{@party_name}</span>
        <% "amount_remaining" -> %>
          <span class="tabular-nums">{Formatting.format_currency(@credit.amount_remaining, @credit.currency)}</span>
        <% "status" -> %>
          <.status_badge status={CreditList.status(@credit)} />
        <% column when column in ~w(document_number currency total_amount source_system inserted_at) -> %>
          <DocumentTable.cell document={@credit} column={column} />
        <% _ -> %>
          <span>-</span>
      <% end %>
    </td>
    """
  end
end
