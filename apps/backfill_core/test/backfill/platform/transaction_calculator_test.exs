# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.TransactionCalculatorTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Platform
  alias Backfill.Platform.TransactionCalculator

  import Backfill.TenantsFixtures

  setup do
    %{tenant: tenant_fixture()}
  end

  describe "native calculation" do
    test "uses tenant functional currency when the draft does not carry one", %{tenant: tenant} do
      Platform.update_tenant_functional_currency!(
        tenant,
        %{functional_currency: "EUR"},
        tenant: tenant.id,
        authorize?: false
      )

      assert {:ok, calculation} =
               TransactionCalculator.calculate(
                 tenant_id: tenant.id,
                 draft: %{"lines" => [%{"quantity" => "2", "unit_price" => "1.25"}]}
               )

      assert calculation["totals"]["currency"] == "EUR"
      assert calculation["totals"]["subtotal"] == "2.50"
    end

    test "multiplies at full precision and rounds only at the currency boundary", %{
      tenant: tenant
    } do
      assert {:ok, jpy} =
               TransactionCalculator.calculate(
                 tenant_id: tenant.id,
                 draft: %{
                   "currency" => "JPY",
                   "lines" => [%{"quantity" => "2.5", "unit_price" => "1.4"}]
                 }
               )

      assert jpy["totals"]["subtotal"] == "4"

      assert {:ok, kwd} =
               TransactionCalculator.calculate(
                 tenant_id: tenant.id,
                 draft: %{
                   "currency" => "KWD",
                   "lines" => [%{"quantity" => "1.005", "unit_price" => "1.001"}]
                 }
               )

      assert kwd["totals"]["subtotal"] == "1.006"
    end

    test "computes host-owned subtotal and total without executable providers", %{tenant: tenant} do
      assert {:ok, calculation} =
               TransactionCalculator.calculate(
                 tenant_id: tenant.id,
                 draft: draft(lines: [%{"amount" => "10.25"}, %{"amount" => "15.25"}])
               )

      assert calculation["acceptedComponents"] == []
      assert calculation["totals"]["subtotal"] == "25.50"
      assert calculation["totals"]["total"] == "25.50"
    end

    test "computes host-owned totals from canonical line_items", %{tenant: tenant} do
      assert {:ok, calculation} =
               TransactionCalculator.calculate(
                 tenant_id: tenant.id,
                 draft:
                   draft(
                     lines: [],
                     line_items: [%{"amount" => "180.00", "line_type" => "product"}]
                   )
               )

      assert calculation["totals"]["subtotal"] == "180.00"
      assert calculation["totals"]["total"] == "180.00"
    end

    test "stringifies date structs before hashing API drafts", %{tenant: tenant} do
      assert {:ok, calculation} =
               TransactionCalculator.calculate(
                 tenant_id: tenant.id,
                 draft:
                   draft(
                     document_date: ~D[2026-07-10],
                     issued_at: ~U[2026-07-10 12:30:00Z],
                     lines: [%{"amount" => "25.00"}]
                   )
               )

      assert is_binary(calculation["draftHash"])
      assert calculation["totals"]["total"] == "25.00"
    end

    test "includes native line tax components without executable providers", %{tenant: tenant} do
      assert {:ok, calculation} =
               TransactionCalculator.calculate(
                 tenant_id: tenant.id,
                 draft:
                   draft(
                     lines: [
                       %{
                         "amount" => "100.00",
                         "tax_amount" => "8.25",
                         "tax_status" => "taxable"
                       },
                       %{
                         "amount" => "50.00",
                         "tax_amount" => "4.00",
                         "tax_status" => "exempt"
                       }
                     ]
                   )
               )

      assert [
               %{
                 "namespace" => "native",
                 "id" => "line_tax",
                 "type" => "tax",
                 "label" => "Line tax",
                 "amount" => "8.25"
               }
             ] = calculation["acceptedComponents"]

      assert calculation["totals"]["subtotal"] == "150.00"
      assert calculation["totals"]["tax"] == "8.25"
      assert calculation["totals"]["total"] == "158.25"
    end

    test "accepts Decimal values in nested line tax details", %{tenant: tenant} do
      assert {:ok, calculation} =
               TransactionCalculator.calculate(
                 tenant_id: tenant.id,
                 draft:
                   draft(
                     lines: [
                       %{
                         "amount" => "100.00",
                         "tax_amount" => Decimal.new("10.00"),
                         "tax_status" => "taxable",
                         "tax_details" => [
                           %{
                             "taxable_amount" => Decimal.new("100.00"),
                             "rate" => Decimal.new("0.10")
                           }
                         ]
                       }
                     ]
                   )
               )

      assert calculation["totals"]["tax"] == "10.00"
      assert calculation["totals"]["total"] == "110.00"
    end

    test "a saved provider selection fails closed without running its code", %{tenant: tenant} do
      Platform.update_tenant!(
        tenant,
        %{calculation_settings: %{"providers" => %{"tax" => "retired-tax"}}},
        tenant: tenant.id,
        authorize?: false
      )

      assert {:error, calculation} =
               TransactionCalculator.calculate(
                 tenant_id: tenant.id,
                 mode: :save,
                 draft: draft(lines: [%{"amount" => "100.00"}])
               )

      assert [%{"code" => "retired_calculation_provider"}] = calculation["errors"]

      assert {:error, ^calculation} =
               TransactionCalculator.enrich_transaction_payload(%{}, calculation)
    end

    test "historical provider evidence is preserved and prevents silent replacement", %{
      tenant: tenant
    } do
      previous = %{
        "metadata" => %{
          "calculation" => %{
            "accepted_components" => [
              %{"namespace" => "old-tax", "amount" => "12.00", "type" => "tax"}
            ]
          }
        }
      }

      assert {:error, calculation} =
               TransactionCalculator.calculate(
                 tenant_id: tenant.id,
                 mode: :save,
                 previous: previous,
                 draft: draft(lines: [%{"amount" => "100.00"}])
               )

      assert [%{"code" => "retired_calculation_provider"}] = calculation["errors"]
      assert get_in(previous, ["metadata", "calculation", "accepted_components"]) != []
    end

    test "native tax enrichment is stable across repeated saves", %{tenant: tenant} do
      payload = draft(lines: [%{"amount" => "100.00", "tax_amount" => "8.25"}])

      assert {:ok, calculation} =
               TransactionCalculator.calculate(tenant_id: tenant.id, draft: payload)

      assert {:ok, first} = TransactionCalculator.enrich_transaction_payload(payload, calculation)
      assert {:ok, repeated} = TransactionCalculator.calculate(tenant_id: tenant.id, draft: first)
      assert {:ok, second} = TransactionCalculator.enrich_transaction_payload(first, repeated)
      assert first["lines"] == second["lines"]
      assert first["total_amount"] == second["total_amount"]
      assert second["total_amount"] == "108.25"
    end

    test "native drafts have the same hash in preview and save", %{tenant: tenant} do
      payload = draft(lines: [%{"amount" => "11.50"}])

      assert {:ok, preview} =
               TransactionCalculator.calculate(tenant_id: tenant.id, draft: payload)

      assert {:ok, saved} =
               TransactionCalculator.calculate(tenant_id: tenant.id, draft: payload, mode: :save)

      assert preview["draftHash"] == saved["draftHash"]
    end
  end

  defp draft(attrs) do
    attrs
    |> Map.new(fn {key, value} -> {to_string(key), value} end)
    |> Map.put_new("currency", "USD")
  end
end
