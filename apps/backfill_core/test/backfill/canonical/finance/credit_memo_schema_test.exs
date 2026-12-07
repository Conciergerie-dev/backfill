# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Finance.CreditMemoSchemaTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.CreditMemo
  alias Backfill.Contracts.SchemaArtifacts
  alias Backfill.Inbound.Payloads.CreditMemo, as: CreditMemoPayload

  setup do
    schema =
      :credit_memo
      |> SchemaArtifacts.read!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "generated credit memo schema artifact is up to date" do
    refute SchemaArtifacts.drift?(:credit_memo)
  end

  test "canonical credit memo matches JSON schema", %{schema: schema} do
    payload_attrs = %{
      "memo_id" => "cm_123",
      "connection_id" => "conn_123",
      "source_system" => "netsuite",
      "document_number" => "CM-001",
      "customer_id" => "cust_123",
      "invoice_id" => "inv_123",
      "status" => "open",
      "approval_status" => "pending_approval",
      "memo" => "Customer credit note",
      "currency" => "USD",
      "total_amount" => "100.00",
      "document_date" => "2026-04-01",
      "effective_date" => "2026-04-02",
      "issued_at" => DateTime.utc_now(),
      "lines" => [
        %{
          "description" => "Returned service",
          "amount" => "100.00",
          "account_id" => "acct-returns",
          "class_id" => "class-returns",
          "location_id" => "loc-west",
          "dimensions" => %{"class" => "Returns", "location" => "West"}
        }
      ]
    }

    {:ok, validated_payload} = CreditMemoPayload.validate(payload_attrs)
    canonical = CreditMemo.from_payload(validated_payload)
    map_for_export = CreditMemo.to_map(canonical)

    assert canonical.memo == "Customer credit note"
    assert map_for_export["memo"] == "Customer credit note"
    assert canonical.approval_status == "pending_approval"
    assert canonical.document_date == ~D[2026-04-01]
    assert canonical.effective_date == ~D[2026-04-02]
    assert map_for_export["approval_status"] == "pending_approval"
    assert map_for_export["document_date"] == "2026-04-01"
    assert map_for_export["effective_date"] == "2026-04-02"
    assert [line] = map_for_export["lines"]
    assert line["account_id"] == "acct-returns"
    assert line["class_id"] == "class-returns"
    assert line["location_id"] == "loc-west"
    assert line["dimensions"] == %{"class" => "Returns", "location" => "West"}
    assert :ok = ExJsonSchema.Validator.validate(schema, map_for_export)
  end

  test "derives document and effective dates from issued_at when normalized dates are absent" do
    payload_attrs = %{
      "memo_id" => "cm_dates_123",
      "connection_id" => "conn_123",
      "source_system" => "netsuite",
      "status" => "open",
      "currency" => "USD",
      "total_amount" => "100.00",
      "issued_at" => ~U[2026-04-10 00:00:00Z]
    }

    {:ok, validated_payload} = CreditMemoPayload.validate(payload_attrs)
    canonical = CreditMemo.from_payload(validated_payload)
    map_for_export = CreditMemo.to_map(canonical)

    assert canonical.document_date == ~D[2026-04-10]
    assert canonical.effective_date == ~D[2026-04-10]
    assert map_for_export["document_date"] == "2026-04-10"
    assert map_for_export["effective_date"] == "2026-04-10"
  end
end
