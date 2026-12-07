# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Finance.InvoiceSchemaTest do
  use ExUnit.Case, async: true
  alias Backfill.Canonical.Invoice
  alias Backfill.Contracts.SchemaArtifacts
  alias Backfill.Inbound.Payloads.Invoice, as: InvoicePayload

  @schema_path Application.app_dir(:backfill_core, "priv/schemas/finance/invoice/v1.json")

  setup do
    schema =
      @schema_path
      |> File.read!()
      |> Jason.decode!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "generated invoice schema artifact is up to date" do
    artifact =
      @schema_path
      |> File.read!()
      |> Jason.decode!()

    assert artifact == SchemaArtifacts.schema!(:invoice)
  end

  test "canonical invoice matches JSON schema", %{schema: schema} do
    payload_attrs = %{
      "invoice_id" => "inv_123",
      "source_id" => "inv_123",
      "connection_id" => "conn_123",
      "currency" => "USD",
      "total_amount" => "100.00",
      "lines" => [
        %{
          "description" => "Line 1",
          "amount" => "100.00",
          "sku" => "abc",
          "class_id" => "class-consulting",
          "location_id" => "loc-east",
          "dimensions" => %{"class" => "Consulting", "location" => "East"}
        }
      ],
      "approval_status" => "draft",
      "document_date" => "2026-04-01",
      "effective_date" => "2026-04-02",
      "issued_at" => DateTime.utc_now(),
      "source_system" => "stripe",
      "memo" => "Customer-facing note",
      "tax_behavior" => "exclusive",
      "discount_details" => [
        %{"discount_id" => "disc_123", "amount" => "5.00", "reason" => "promo"}
      ],
      "shipping_details" => %{"method" => "ground", "carrier" => "UPS"},
      "billing_address" => %{"line1" => "100 Billing St", "city" => "Austin"},
      "shipping_address" => %{"line1" => "200 Shipping St", "city" => "Dallas"},
      "ship_method" => "ground"
    }

    {:ok, validated_payload} = InvoicePayload.validate(payload_attrs)
    canonical = Invoice.from_payload(validated_payload)
    map_for_export = Invoice.to_map(canonical)

    assert map_for_export["subtotal"] == "100.00"
    assert map_for_export["tax_amount"] == "0"
    assert map_for_export["discount_amount"] == "0"
    assert canonical.memo == "Customer-facing note"
    assert map_for_export["memo"] == "Customer-facing note"
    assert map_for_export["tax_behavior"] == "exclusive"

    assert map_for_export["discount_details"] == [
             %{"discount_id" => "disc_123", "amount" => "5.00", "reason" => "promo"}
           ]

    assert map_for_export["shipping_details"] == %{"method" => "ground", "carrier" => "UPS"}
    assert map_for_export["billing_address"] == %{"line1" => "100 Billing St", "city" => "Austin"}
    assert map_for_export["ship_method"] == "ground"

    assert map_for_export["shipping_address"] == %{
             "line1" => "200 Shipping St",
             "city" => "Dallas"
           }

    assert canonical.approval_status == "draft"
    assert canonical.document_date == ~D[2026-04-01]
    assert canonical.effective_date == ~D[2026-04-02]
    assert map_for_export["approval_status"] == "draft"
    assert map_for_export["document_date"] == "2026-04-01"
    assert map_for_export["effective_date"] == "2026-04-02"
    assert [line] = map_for_export["lines"]
    assert line["class_id"] == "class-consulting"
    assert line["location_id"] == "loc-east"
    assert line["detail"]["type"] == "item"
    assert line["detail"]["item_id"] == nil
    assert line["detail"]["sku"] == "abc"
    assert line["dimensions"] == %{"class" => "Consulting", "location" => "East"}
    refute Map.has_key?(map_for_export, "totals")

    # Validate against schema
    assert :ok = ExJsonSchema.Validator.validate(schema, map_for_export)
  end

  test "derives invoice document and effective dates from issued_at instead of due_at" do
    payload_attrs = %{
      "invoice_id" => "inv_dates_123",
      "connection_id" => "conn_123",
      "currency" => "USD",
      "total_amount" => "100.00",
      "lines" => [
        %{
          "description" => "Line 1",
          "amount" => "100.00"
        }
      ],
      "issued_at" => ~U[2026-04-10 00:00:00Z],
      "due_at" => ~U[2026-05-10 00:00:00Z],
      "source_system" => "stripe"
    }

    {:ok, validated_payload} = InvoicePayload.validate(payload_attrs)
    canonical = Invoice.from_payload(validated_payload)
    map_for_export = Invoice.to_map(canonical)

    assert canonical.document_date == ~D[2026-04-10]
    assert canonical.effective_date == ~D[2026-04-10]
    assert map_for_export["document_date"] == "2026-04-10"
    assert map_for_export["effective_date"] == "2026-04-10"
  end

  test "catches schema violations (e.g. if we broke the struct)", %{schema: schema} do
    # Manually create a bad map that mimics a broken struct transformation
    bad_map = %{
      "source_id" => "inv_123",
      "currency" => 123,
      "total_amount" => 100
    }

    assert {:error, errors} = ExJsonSchema.Validator.validate(schema, bad_map)

    assert Enum.any?(errors, fn {msg, _path} ->
             String.contains?(msg, "Required") and String.contains?(msg, "source_system")
           end)

    refute Enum.any?(errors, fn {msg, _path} ->
             String.contains?(msg, "Required") and String.contains?(msg, "connection_id")
           end)

    assert Enum.any?(errors, fn {msg, _path} ->
             String.contains?(msg, "Required") and String.contains?(msg, "lines")
           end)

    assert Enum.any?(errors, fn {msg, path} ->
             String.contains?(msg, "Type mismatch. Expected String but got Integer") and
               error_path_matches?(path, "currency")
           end)

    assert Enum.any?(errors, fn {msg, path} ->
             String.contains?(msg, "Type mismatch. Expected String but got Integer") and
               error_path_matches?(path, "total_amount")
           end)
  end

  test "derives canonical totals from calculation line types" do
    payload_attrs = %{
      "invoice_id" => "inv_calc_123",
      "source_id" => "inv_calc_123",
      "currency" => "USD",
      "total_amount" => "115.25",
      "lines" => [
        %{
          "line_type" => "line_item",
          "description" => "Product",
          "amount" => "100.00"
        },
        %{
          "line_type" => "discount",
          "description" => "Discount",
          "amount" => "5.00"
        },
        %{
          "line_type" => "shipping",
          "description" => "Shipping",
          "amount" => "12.00"
        },
        %{
          "line_type" => "tax",
          "description" => "Sales tax",
          "amount" => "8.25"
        }
      ],
      "issued_at" => DateTime.utc_now(),
      "source_system" => "manual"
    }

    {:ok, validated_payload} = InvoicePayload.validate(payload_attrs)

    canonical = Invoice.from_payload(validated_payload)

    assert Decimal.equal?(canonical.subtotal, Decimal.new("100.00"))
    assert Decimal.equal?(canonical.discount_amount, Decimal.new("5.00"))
    assert Decimal.equal?(canonical.tax_amount, Decimal.new("8.25"))
    assert Decimal.equal?(canonical.total_amount, Decimal.new("115.25"))
  end

  test "round-trips native line tax fields through canonical" do
    payload_attrs = %{
      "invoice_id" => "inv_tax_1",
      "source_id" => "inv_tax_1",
      "currency" => "USD",
      "total_amount" => "108.25",
      "lines" => [
        %{
          "description" => "Widget",
          "amount" => "100.00",
          "tax_code" => "US-CA",
          "tax_amount" => "8.25",
          "taxable_amount" => "100.00",
          "tax_rate" => "0.0825",
          "tax_status" => "taxable"
        }
      ],
      "issued_at" => DateTime.utc_now(),
      "source_system" => "manual"
    }

    {:ok, validated} = InvoicePayload.validate(payload_attrs)
    canonical = Invoice.from_payload(validated)

    [line] = canonical.line_items
    assert line.tax_code == "US-CA"
    assert Decimal.equal?(line.tax_amount, Decimal.new("8.25"))
    assert Decimal.equal?(line.taxable_amount, Decimal.new("100.00"))
    assert Decimal.equal?(line.tax_rate, Decimal.new("0.0825"))
    assert line.tax_status == "taxable"
  end

  test "preserves tax_exempt_reason when tax_status is exempt" do
    payload_attrs = %{
      "invoice_id" => "inv_exempt_1",
      "source_id" => "inv_exempt_1",
      "currency" => "USD",
      "total_amount" => "100.00",
      "lines" => [
        %{
          "description" => "Exempt item",
          "amount" => "100.00",
          "tax_status" => "exempt",
          "tax_exempt_reason" => "Non-profit customer"
        }
      ],
      "issued_at" => DateTime.utc_now(),
      "source_system" => "manual"
    }

    {:ok, validated} = InvoicePayload.validate(payload_attrs)
    canonical = Invoice.from_payload(validated)

    [line] = canonical.line_items
    assert line.tax_status == "exempt"
    assert line.tax_exempt_reason == "Non-profit customer"
  end

  test "rejects invalid native line tax fields at inbound validation" do
    payload_attrs = %{
      "invoice_id" => "inv_bad_tax_1",
      "source_id" => "inv_bad_tax_1",
      "currency" => "USD",
      "total_amount" => "100.00",
      "lines" => [
        %{
          "description" => "Bad tax",
          "amount" => "100.00",
          "tax_rate" => "not-a-decimal",
          "tax_status" => "non_taxable"
        }
      ],
      "issued_at" => DateTime.utc_now(),
      "source_system" => "manual"
    }

    assert {:error, {:invalid_payload, errors}} = InvoicePayload.validate(payload_attrs)

    assert errors[:lines] == [
             "must be a list of line items with amount, description, and valid tax fields"
           ]
  end

  defp error_path_matches?(path, field) when is_binary(path), do: String.contains?(path, field)

  defp error_path_matches?(path, field) when is_list(path) do
    Enum.any?(path, &(to_string(&1) == field))
  end

  defp error_path_matches?(path, field), do: inspect(path) |> String.contains?(field)
end
