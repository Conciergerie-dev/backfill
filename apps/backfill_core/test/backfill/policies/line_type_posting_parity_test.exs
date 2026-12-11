# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.LineTypePostingParityTest do
  use ExUnit.Case, async: true

  alias Backfill.Connectors.Shared.LineNormalization

  alias Backfill.Policies.{
    CreditMemoPack,
    InvoicePack,
    SalesReceiptPack,
    VendorBillPack,
    VendorCreditPack
  }

  alias Backfill.Resources.CanonicalVersion

  test "every valid connector line type is classified for posting or non-posting" do
    classified =
      LineNormalization.postable_sales_line_types() ++
        LineNormalization.postable_purchase_line_types() ++
        LineNormalization.non_posting_line_types()

    assert Enum.sort(LineNormalization.valid_line_types()) == Enum.sort(Enum.uniq(classified))
  end

  test "sales policy packs post every relevant postable connector line type" do
    for line_type <- LineNormalization.postable_sales_line_types(),
        {pack_name, pack} <- sales_pack_cases(line_type) do
      {version, source_line_id} = sales_version(line_type)

      assert {:ok, result} = pack.execute(version, sales_config()),
             "#{pack_name} failed to post #{line_type}"

      assert_balanced(result.lines, "#{pack_name} #{line_type}")
      assert_source_line_posted(result.lines, source_line_id, "#{pack_name} #{line_type}")
    end
  end

  test "purchase policy packs post every relevant postable connector line type" do
    for line_type <- LineNormalization.postable_purchase_line_types(),
        {pack_name, pack} <- purchase_pack_cases() do
      {version, source_line_id} = purchase_version(line_type)

      assert {:ok, result} = pack.execute(version, purchase_config()),
             "#{pack_name} failed to post #{line_type}"

      assert_balanced(result.lines, "#{pack_name} #{line_type}")
      assert_source_line_posted(result.lines, source_line_id, "#{pack_name} #{line_type}")
    end
  end

  test "non-posting connector line types are explicit and remain balanced at zero amount" do
    for line_type <- LineNormalization.non_posting_line_types(),
        {pack_name, pack, version_builder, config} <- all_pack_cases() do
      {version, source_line_id} = version_builder.(line_type, "0.00")

      assert {:ok, result} = pack.execute(version, config.()),
             "#{pack_name} failed to ignore non-posting #{line_type}"

      assert_balanced(result.lines, "#{pack_name} #{line_type}")

      refute source_line_posted?(result.lines, source_line_id),
             "#{pack_name} unexpectedly posted non-posting #{line_type}"
    end
  end

  defp sales_pack_cases("discount") do
    [
      {"invoice", InvoicePack},
      {"sales_receipt", SalesReceiptPack}
    ]
  end

  defp sales_pack_cases(_line_type) do
    [
      {"invoice", InvoicePack},
      {"sales_receipt", SalesReceiptPack},
      {"credit_memo", CreditMemoPack}
    ]
  end

  defp purchase_pack_cases do
    [
      {"vendor_bill", VendorBillPack},
      {"vendor_credit", VendorCreditPack}
    ]
  end

  defp all_pack_cases do
    [
      {"invoice", InvoicePack, &sales_version/2, &sales_config/0},
      {"sales_receipt", SalesReceiptPack, &sales_version/2, &sales_config/0},
      {"credit_memo", CreditMemoPack, &sales_version/2, &sales_config/0},
      {"vendor_bill", VendorBillPack, &purchase_version/2, &purchase_config/0},
      {"vendor_credit", VendorCreditPack, &purchase_version/2, &purchase_config/0}
    ]
  end

  defp sales_version(line_type, amount \\ "10.00") do
    source_line_id = "tested_#{line_type}"
    amount = Decimal.new(amount)

    {lines, total_amount} = sales_lines(line_type, amount, source_line_id)

    {
      version_fixture(%{
        total_amount: total_amount,
        lines: lines,
        payload: %{"customer" => %{"name" => "Line Type Parity"}}
      }),
      source_line_id
    }
  end

  defp sales_lines("discount", _amount, source_line_id) do
    {
      [
        balancing_revenue_line(),
        %{
          "description" => "Test discount",
          "amount" => Decimal.new("2.00"),
          "line_type" => "discount",
          "line_ref" => source_line_id
        }
      ],
      Decimal.new("8.00")
    }
  end

  defp sales_lines("tax", _amount, source_line_id) do
    {
      [
        balancing_revenue_line(),
        %{
          "description" => "Test tax",
          "amount" => Decimal.new("2.00"),
          "line_type" => "tax",
          "line_ref" => source_line_id
        }
      ],
      Decimal.new("12.00")
    }
  end

  defp sales_lines(line_type, amount, source_line_id) do
    {
      [
        %{
          "description" => "Test #{line_type}",
          "amount" => amount,
          "line_type" => line_type,
          "line_ref" => source_line_id
        }
      ],
      amount
    }
  end

  defp balancing_revenue_line do
    %{
      "description" => "Balancing revenue",
      "amount" => Decimal.new("10.00"),
      "line_type" => "line_item",
      "line_ref" => "balancing_revenue"
    }
  end

  defp purchase_version(line_type, amount \\ "10.00") do
    source_line_id = "tested_#{line_type}"

    {
      version_fixture(%{
        total_amount: Decimal.new(amount),
        lines: [
          %{
            description: "Test #{line_type}",
            amount: amount,
            line_type: line_type,
            line_ref: source_line_id,
            id: source_line_id
          }
        ],
        payload: %{
          "vendor" => %{"name" => "Line Type Parity"},
          "vendor_id" => "vendor_line_type_parity"
        }
      }),
      source_line_id
    }
  end

  defp version_fixture(attrs) do
    defaults = %{
      id: Ecto.UUID.generate(),
      currency: "USD",
      total_amount: Decimal.new("10.00"),
      document_date: Date.utc_today(),
      lines: [],
      payload: %{}
    }

    struct(CanonicalVersion, Map.merge(defaults, attrs))
  end

  defp sales_config do
    %{
      account_map: %{
        "ar" => %{id: Ecto.UUID.generate(), code: nil},
        "cash" => %{id: Ecto.UUID.generate(), code: nil},
        "revenue" => %{id: Ecto.UUID.generate(), code: nil},
        "shipping_income" => %{id: Ecto.UUID.generate(), code: nil},
        "tax" => %{id: Ecto.UUID.generate(), code: nil},
        "discount" => %{id: Ecto.UUID.generate(), code: nil}
      }
    }
  end

  defp purchase_config do
    %{
      account_map: %{
        "ap" => %{id: Ecto.UUID.generate(), code: nil},
        "expense" => %{id: Ecto.UUID.generate(), code: nil},
        "inventory" => %{id: Ecto.UUID.generate(), code: nil},
        "shipping_cost" => %{id: Ecto.UUID.generate(), code: nil},
        "tax_recoverable" => %{id: Ecto.UUID.generate(), code: nil}
      },
      tenant_settings: %{vat_settings: %{"deduction" => "full"}}
    }
  end

  defp assert_balanced(lines, context) do
    debits = sum_journal_amount(lines, :debit_amount)
    credits = sum_journal_amount(lines, :credit_amount)

    assert Decimal.equal?(debits, credits),
           "#{context} expected balanced journal lines, got debits=#{Decimal.to_string(debits)} credits=#{Decimal.to_string(credits)}"
  end

  defp assert_source_line_posted(lines, source_line_id, context) do
    assert source_line_posted?(lines, source_line_id),
           "#{context} did not produce a journal line for #{source_line_id}"
  end

  defp source_line_posted?(lines, source_line_id) do
    Enum.any?(lines, &(Map.get(&1, :source_line_id) == source_line_id))
  end

  defp sum_journal_amount(lines, field) do
    lines
    |> Enum.map(&(Map.get(&1, field) || Decimal.new("0")))
    |> Enum.reduce(Decimal.new("0"), &Decimal.add/2)
    |> Decimal.round(2)
  end
end
