# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Live.Canonical.TransactionCalculationTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.Live.Canonical.TransactionCalculation

  test "assign_defaults and reset manage shared calculation assigns" do
    socket =
      %Phoenix.LiveView.Socket{
        assigns: %{__changed__: %{}}
      }
      |> TransactionCalculation.assign_defaults()
      |> Phoenix.Component.assign(:calculation, %{"conflicts" => [%{"componentType" => "tax"}]})
      |> Phoenix.Component.assign(:calculation_status, :ready)
      |> Phoenix.Component.assign(:calculation_stale?, true)
      |> TransactionCalculation.reset()

    assert socket.assigns.calculation == nil
    assert socket.assigns.calculation_status == :idle
    assert socket.assigns.calculation_errors == []
    assert socket.assigns.calculation_stale? == false
    assert socket.assigns.last_calculated_draft_hash == nil
  end

  test "save_blocked?/1 only blocks non-stale conflicts" do
    assert TransactionCalculation.save_blocked?(%{
             calculation_stale?: false,
             calculation: %{"conflicts" => [%{"componentType" => "tax"}]}
           })

    refute TransactionCalculation.save_blocked?(%{
             calculation_stale?: true,
             calculation: %{"conflicts" => [%{"componentType" => "tax"}]}
           })

    refute TransactionCalculation.save_blocked?(%{
             calculation_stale?: false,
             calculation: %{"conflicts" => []}
           })
  end

  test "error_message/1 renders calculation failures without dumping internal maps" do
    calculation = %{
      "errors" => [%{"message" => "Tax provider is unavailable", "debug" => %{secret: "x"}}],
      "conflicts" => [%{"message" => "Choose one tax provider"}]
    }

    assert TransactionCalculation.error_message(calculation) ==
             "Tax provider is unavailable; Choose one tax provider"
  end
end
