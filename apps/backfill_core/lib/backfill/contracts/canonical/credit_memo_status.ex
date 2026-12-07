# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Canonical.CreditMemoStatus do
  @moduledoc """
  Shared credit memo display-status helpers for list and dataset consumers.

  Credit memos persist approval and application state separately, but list-style
  surfaces expose a single displayed status:

  - `void` when the memo is voided
  - application status once the memo is approved
  - approval status for remaining workflow states
  """

  @approval_filter_values ~w(draft pending_approval rejected void)
  @application_filter_values ~w(open partially_applied applied)
  @display_values @approval_filter_values ++ @application_filter_values

  def approval_filter_values, do: @approval_filter_values
  def application_filter_values, do: @application_filter_values
  def display_values, do: @display_values

  def display_status(document_or_map) when is_map(document_or_map) do
    approval_status =
      Map.get(document_or_map, :approval_status, Map.get(document_or_map, "approval_status"))

    application_status =
      Map.get(
        document_or_map,
        :application_status,
        Map.get(document_or_map, "application_status")
      )

    display_status(approval_status, application_status)
  end

  def display_status(:void, _application_status), do: "void"
  def display_status("void", _application_status), do: "void"
  def display_status(:approved, application_status), do: stringify(application_status)
  def display_status("approved", application_status), do: stringify(application_status)
  def display_status(approval_status, _application_status), do: stringify(approval_status)

  def approval_filter?(status) when is_binary(status), do: status in @approval_filter_values
  def approval_filter?(_status), do: false

  def application_filter?(status) when is_binary(status), do: status in @application_filter_values
  def application_filter?(_status), do: false

  def parse_approval_status("draft"), do: :draft
  def parse_approval_status("pending_approval"), do: :pending_approval
  def parse_approval_status("rejected"), do: :rejected
  def parse_approval_status("void"), do: :void
  def parse_approval_status(_status), do: nil

  def parse_application_status("open"), do: :open
  def parse_application_status("partially_applied"), do: :partially_applied
  def parse_application_status("applied"), do: :applied
  def parse_application_status(_status), do: nil

  defp stringify(nil), do: nil
  defp stringify(status) when is_atom(status), do: Atom.to_string(status)
  defp stringify(status), do: status
end
