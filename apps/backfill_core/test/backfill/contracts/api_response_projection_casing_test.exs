# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.ApiResponseProjectionCasingTest do
  use ExUnit.Case, async: true

  alias Backfill.Contracts.Projection

  @api_projection_modules [
    Backfill.Contracts.Surface.AccountProjections,
    Backfill.Contracts.Surface.BankTransferProjections,
    Backfill.Contracts.Surface.BillPaymentProjections,
    Backfill.Contracts.Surface.CreditMemoProjections,
    Backfill.Contracts.Surface.DepositProjections,
    Backfill.Contracts.Surface.ExpenseProjections,
    Backfill.Contracts.Surface.InvoiceProjections,
    Backfill.Contracts.Surface.ItemProjections,
    Backfill.Contracts.Surface.PaymentProjections,
    Backfill.Contracts.Surface.PurchaseOrderProjections,
    Backfill.Contracts.Surface.QuoteProjections,
    Backfill.Contracts.Surface.RefundReceiptProjections,
    Backfill.Contracts.Surface.SalesOrderProjections,
    Backfill.Contracts.Surface.SalesReceiptProjections,
    Backfill.Contracts.Surface.VendorBillProjections,
    Backfill.Contracts.Surface.VendorCreditProjections
  ]

  test "API response projections expose snake_case schema properties" do
    violations =
      @api_projection_modules
      |> Enum.flat_map(fn projection_module ->
        spec = projection_module.api()
        assert spec.casing == :snake_case

        spec
        |> Projection.json_schema!()
        |> uppercase_property_paths([inspect(projection_module)])
      end)

    assert violations == []
  end

  defp uppercase_property_paths(%{"properties" => properties} = schema, path) do
    property_violations =
      properties
      |> Enum.flat_map(fn {key, value} ->
        key_path = path ++ [key]

        key_violations =
          if key =~ ~r/[A-Z]/ do
            [Enum.join(key_path, ".")]
          else
            []
          end

        key_violations ++ uppercase_property_paths(value, key_path)
      end)

    property_violations ++ uppercase_property_paths(Map.get(schema, "items"), path)
  end

  defp uppercase_property_paths(%{"items" => items}, path) do
    uppercase_property_paths(items, path)
  end

  defp uppercase_property_paths(%{} = schema, path) do
    schema
    |> Map.values()
    |> Enum.flat_map(&uppercase_property_paths(&1, path))
  end

  defp uppercase_property_paths(values, path) when is_list(values) do
    Enum.flat_map(values, &uppercase_property_paths(&1, path))
  end

  defp uppercase_property_paths(_value, _path), do: []
end
