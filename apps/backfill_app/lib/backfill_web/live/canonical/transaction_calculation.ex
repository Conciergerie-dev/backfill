# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Live.Canonical.TransactionCalculation do
  @moduledoc """
  Shared calculation state and event orchestration for canonical transaction forms.

  The host form remains responsible for building its draft shape and persisting
  the enriched payload. This module owns the common LiveView-side mechanics:
  calculation assigns, recalculation, stale-state
  tracking, and save blocking for unchanged conflicted drafts.
  """
  import Phoenix.Component, only: [assign: 3]

  alias Backfill.Platform.TransactionCalculator

  @default_assigns [
    calculation: nil,
    calculation_status: :idle,
    calculation_errors: [],
    calculation_stale?: false,
    last_calculated_draft_hash: nil
  ]

  @type calculation_option ::
          {:entity_type, String.t() | (Phoenix.LiveView.Socket.t() -> String.t())}
          | {:operation, String.t() | (Phoenix.LiveView.Socket.t() -> String.t())}
          | {:previous, any() | (Phoenix.LiveView.Socket.t() -> any())}
          | {:changes, [String.t()] | (Phoenix.LiveView.Socket.t() -> [String.t()])}

  @spec assign_defaults(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def assign_defaults(socket) do
    Enum.reduce(@default_assigns, socket, fn {key, value}, acc -> assign(acc, key, value) end)
  end

  @spec reset(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def reset(socket), do: assign_defaults(socket)

  @spec mark_stale(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def mark_stale(socket) do
    if socket.assigns[:last_calculated_draft_hash] do
      assign(socket, :calculation_stale?, true)
    else
      socket
    end
  end

  @spec save_blocked?(map()) :: boolean()
  def save_blocked?(assigns) do
    !Map.get(assigns, :calculation_stale?, false) and
      get_in(assigns, [:calculation, "conflicts"]) not in [nil, []]
  end

  @spec recalculate(
          Phoenix.LiveView.Socket.t(),
          (Phoenix.LiveView.Socket.t() -> map()),
          keyword()
        ) ::
          {:noreply, Phoenix.LiveView.Socket.t()}
  def recalculate(socket, build_draft_fun, opts \\ []) do
    socket
    |> calculate(:preview, build_draft_fun, opts)
    |> handle_result(socket)
  end

  @spec save_blocked_by_current_conflicts?(
          Phoenix.LiveView.Socket.t(),
          (Phoenix.LiveView.Socket.t() -> map()),
          keyword()
        ) :: boolean()
  def save_blocked_by_current_conflicts?(socket, build_draft_fun, opts \\ []) do
    save_blocked?(socket.assigns) and
      current_draft_matches_calculation?(socket, build_draft_fun, opts)
  end

  @spec calculate(
          Phoenix.LiveView.Socket.t(),
          :preview | :save,
          (Phoenix.LiveView.Socket.t() -> map()),
          keyword()
        ) :: {:ok, map()} | {:error, map()}
  def calculate(socket, mode, build_draft_fun, opts \\ []) do
    TransactionCalculator.calculate(
      tenant_id: socket.assigns.tenant.id,
      entity_type: option_value(opts, :entity_type, socket, "Invoice"),
      operation: option_value(opts, :operation, socket, "create"),
      draft: build_draft_fun.(socket),
      previous: option_value(opts, :previous, socket, nil),
      changes: option_value(opts, :changes, socket, []),
      actor: socket.assigns[:actor],
      mode: mode
    )
  end

  @spec assign_result(Phoenix.LiveView.Socket.t(), map(), atom()) :: Phoenix.LiveView.Socket.t()
  def assign_result(socket, calculation, status) do
    socket
    |> assign(:calculation, calculation)
    |> assign(:calculation_status, status)
    |> assign(:calculation_errors, calculation["errors"] || [])
    |> assign(:calculation_stale?, false)
    |> assign(:last_calculated_draft_hash, calculation["draftHash"])
  end

  @doc "Returns a concise user-facing message for a calculation or persistence error."
  @spec error_message(any()) :: String.t()
  def error_message(%{} = reason) do
    messages =
      (Map.get(reason, "errors", []) ++ Map.get(reason, "conflicts", []))
      |> Enum.map(&Map.get(&1, "message"))
      |> Enum.filter(&(is_binary(&1) and &1 != ""))

    if messages == [], do: "Calculation failed", else: Enum.join(messages, "; ")
  end

  def error_message(reason), do: inspect(reason)

  defp current_draft_matches_calculation?(socket, build_draft_fun, opts) do
    case socket.assigns[:last_calculated_draft_hash] do
      hash when is_binary(hash) ->
        TransactionCalculator.draft_hash(
          option_value(opts, :entity_type, socket, "Invoice"),
          option_value(opts, :operation, socket, "create"),
          build_draft_fun.(socket),
          %{}
        ) == hash

      _ ->
        false
    end
  end

  defp handle_result({:ok, calculation}, socket) do
    {:noreply, assign_result(socket, calculation, :ready)}
  end

  defp handle_result({:error, calculation}, socket) do
    {:noreply, assign_result(socket, calculation, :error)}
  end

  defp option_value(opts, key, socket, default) do
    case Keyword.get(opts, key, default) do
      fun when is_function(fun, 1) -> fun.(socket)
      value -> value
    end
  end
end
