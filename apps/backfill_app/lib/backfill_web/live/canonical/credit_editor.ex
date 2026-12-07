# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Live.Canonical.CreditEditor do
  @moduledoc "Common form defaults and line identity for credit editors."

  import Phoenix.Component, only: [assign: 2, assign: 3]
  alias BackfillWeb.Components.LineItemsEditor

  alias BackfillWeb.Live.Canonical.{
    DocumentEditor,
    DocumentFormTotals,
    DocumentLineItems
  }

  def new_form(socket, selected, fields) do
    socket
    |> DocumentEditor.new_form(selected, fn currency ->
      Map.merge(%{"document_number" => "", "currency" => currency}, fields)
    end)
    |> assign(
      :line_items,
      DocumentLineItems.identify_lines([LineItemsEditor.initial_line_item()])
    )
    |> DocumentFormTotals.reset()
  end

  def prepare_save(socket, params) do
    lines = params |> DocumentEditor.submitted_lines() |> DocumentLineItems.identify_lines()
    assign(socket, submitting: true, line_items: lines)
  end
end
