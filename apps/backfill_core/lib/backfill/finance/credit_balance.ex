# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.CreditBalance do
  @moduledoc "Canonical balance fields for credit memos and vendor credits."

  def open(payload) do
    payload
    |> Map.put("status", "open")
    |> Map.put("application_status", "open")
    |> Map.put("amount_applied", "0")
    |> Map.put("amount_remaining", payload["total_amount"])
  end

  def apply_allocations(payload, applications) do
    total = decimal_or_zero(payload["total_amount"])

    applied =
      Enum.reduce(applications, Decimal.new(0), fn application, sum ->
        Decimal.add(sum, decimal_or_zero(application["amount"]))
      end)

    put_balance(payload, total, applied)
  end

  def update_total(payload, document) do
    case Decimal.cast(payload["total_amount"]) do
      {:ok, total} ->
        projected = put_balance(payload, total, document.amount_applied || Decimal.new(0))

        status =
          if payload["approval_status"] == "void",
            do: "void",
            else: projected["application_status"]

        Map.put(projected, "status", status)

      :error ->
        payload
    end
  end

  defp put_balance(payload, total, applied) do
    remaining = Decimal.sub(total, applied)

    status =
      cond do
        Decimal.compare(remaining, 0) in [:lt, :eq] -> "applied"
        Decimal.compare(applied, 0) == :gt -> "partially_applied"
        true -> "open"
      end

    payload
    |> Map.put("amount_applied", decimal_string(applied))
    |> Map.put("amount_remaining", decimal_string(remaining))
    |> Map.put("application_status", status)
  end

  defp decimal_or_zero(value) do
    case Decimal.cast(value) do
      {:ok, decimal} -> decimal
      :error -> Decimal.new(0)
    end
  end

  def decimal_string(value), do: value |> Decimal.normalize() |> Decimal.to_string(:normal)

  def positive_allocation(value) do
    with {:ok, decimal} <- Decimal.cast(value),
         :gt <- Decimal.compare(decimal, 0) do
      {:ok, decimal}
    else
      _ -> {:error, :invalid_allocation_amount}
    end
  end
end
