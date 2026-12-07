# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.SourcePayloadsTest do
  use Backfill.DataCase, async: true

  import Backfill.TenantsFixtures

  alias Ash
  alias Backfill.Inbound.Finance.InvoiceWorkflow
  alias Backfill.Inbound.SourcePayloads
  alias Backfill.Resources.SourcePayload
  alias Backfill.Resources.TenantConnection
  alias Backfill.Test.TenantRecords

  setup do
    tenant = tenant_fixture()
    %{tenant: tenant, connection: create_connection!(tenant)}
  end

  describe "from_webhook/2" do
    test "builds source payload from Stripe event" do
      event = %{
        "id" => "evt_123abc",
        "type" => "invoice.paid",
        "data" => %{"object" => %{"id" => "in_456"}}
      }

      result = SourcePayloads.from_webhook(:stripe, event)

      assert result.raw_payload == event
      assert result.source_system == "stripe"
      assert result.source_event_id == "evt_123abc"
      assert result.source_event_type == "invoice.paid"
      assert %DateTime{} = result.received_at
    end

    test "builds source payload from QuickBooks event" do
      event = %{
        "Id" => "12345",
        "operation" => "Create",
        "SyncToken" => "0"
      }

      result = SourcePayloads.from_webhook(:quickbooks, event)

      assert result.raw_payload == event
      assert result.source_system == "quickbooks"
      assert result.source_event_id == "12345"
      assert result.source_event_type == "Create"
      assert %DateTime{} = result.received_at
    end

    test "handles missing optional fields" do
      event = %{"id" => "evt_minimal"}

      result = SourcePayloads.from_webhook(:stripe, event)

      assert result.source_event_id == "evt_minimal"
      assert result.source_event_type == nil
    end
  end

  describe "from_api/3" do
    test "builds source payload from API response with options" do
      data = %{"id" => "in_789", "amount" => 1000}

      result = SourcePayloads.from_api(:stripe, data, object_type: "invoice", object_id: "in_789")

      assert result.raw_payload == data
      assert result.source_system == "stripe"
      assert result.source_event_id == "in_789"
      assert result.source_event_type == "api.invoice"
      assert %DateTime{} = result.received_at
    end

    test "extracts object ID from data when not provided" do
      data = %{"Id" => "456", "Name" => "Test Item"}

      result = SourcePayloads.from_api(:quickbooks, data, object_type: "invoice")

      assert result.source_event_id == "456"
      assert result.source_event_type == "api.invoice"
    end

    test "handles missing options gracefully" do
      data = %{"id" => "obj_123"}

      result = SourcePayloads.from_api(:stripe, data)

      assert result.source_event_id == "obj_123"
      assert result.source_event_type == nil
    end
  end

  describe "persist/3" do
    test "persists source payload for a version", %{tenant: tenant, connection: connection} do
      # First create a document with a version
      params = %{"document_type" => "invoice", "payload" => invoice_payload(connection.id)}
      {:ok, result} = InvoiceWorkflow.process(tenant, params)

      version =
        TenantRecords.get!(
          tenant.id,
          Backfill.Resources.CanonicalVersion,
          result.document_version_id
        )

      source_payload =
        SourcePayloads.from_webhook(:stripe, %{
          "id" => "evt_test_#{System.unique_integer()}",
          "type" => "invoice.created",
          "data" => invoice_payload(connection.id)
        })

      assert {:ok, persisted} = SourcePayloads.persist(tenant, version, source_payload)

      assert persisted.version_id == version.id
      assert persisted.source_system == "stripe"
      assert persisted.source_event_type == "invoice.created"
      assert persisted.payload_hash != nil
      assert persisted.payload_size > 0
    end

    test "handles duplicate persistence idempotently", %{tenant: tenant, connection: connection} do
      params = %{"document_type" => "invoice", "payload" => invoice_payload(connection.id)}
      {:ok, result} = InvoiceWorkflow.process(tenant, params)

      version =
        TenantRecords.get!(
          tenant.id,
          Backfill.Resources.CanonicalVersion,
          result.document_version_id
        )

      source_payload =
        SourcePayloads.from_webhook(:stripe, %{
          "id" => "evt_duplicate_#{System.unique_integer()}",
          "type" => "invoice.paid"
        })

      {:ok, first} = SourcePayloads.persist(tenant, version, source_payload)
      {:ok, second} = SourcePayloads.persist(tenant, version, source_payload)

      # Should return the same record, not create a duplicate
      assert first.id == second.id
      assert TenantRecords.count(tenant.id, SourcePayload) == 1
    end

    test "returns ok for nil source payload", %{tenant: tenant, connection: connection} do
      params = %{"document_type" => "invoice", "payload" => invoice_payload(connection.id)}
      {:ok, result} = InvoiceWorkflow.process(tenant, params)

      version =
        TenantRecords.get!(
          tenant.id,
          Backfill.Resources.CanonicalVersion,
          result.document_version_id
        )

      assert {:ok, nil} = SourcePayloads.persist(tenant, version, nil)
    end

    test "computes correct payload hash", %{tenant: tenant, connection: connection} do
      params = %{"document_type" => "invoice", "payload" => invoice_payload(connection.id)}
      {:ok, result} = InvoiceWorkflow.process(tenant, params)

      version =
        TenantRecords.get!(
          tenant.id,
          Backfill.Resources.CanonicalVersion,
          result.document_version_id
        )

      raw_payload = %{"id" => "evt_hash_test", "type" => "invoice.paid"}
      source_payload = SourcePayloads.from_webhook(:stripe, raw_payload)

      {:ok, persisted} = SourcePayloads.persist(tenant, version, source_payload)

      # Verify hash is consistent
      expected_hash =
        :crypto.hash(:sha256, Jason.encode!(raw_payload))
        |> Base.encode16(case: :lower)

      assert persisted.payload_hash == expected_hash
    end
  end

  defp create_connection!(tenant) do
    Ash.create!(
      TenantConnection,
      %{
        connector: "test",
        connection_id: "test_#{System.unique_integer([:positive])}",
        label: "Test Connection",
        enabled: true,
        config: %{}
      },
      tenant: tenant.id
    )
  end

  defp invoice_payload(connection_id) do
    %{
      "invoice_id" => "inv_#{System.unique_integer()}",
      "connection_id" => connection_id,
      "currency" => "USD",
      "total_amount" => "100.00",
      "issued_at" => "2026-01-15T12:00:00Z",
      "lines" => [
        %{"amount" => "100.00", "description" => "Test", "sku" => "sku_1"}
      ]
    }
  end
end
