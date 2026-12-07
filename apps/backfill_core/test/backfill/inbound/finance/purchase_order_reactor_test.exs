# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.PurchaseOrderReactorTest do
  use Backfill.DataCase, async: true
  use Oban.Testing, repo: Backfill.Repo

  alias Ash
  alias Backfill.Inbound.Finance.PurchaseOrderReactor
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.PurchaseOrder
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords
  alias Reactor

  require Ash.Query

  describe "Reactor.run/2" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()

      connection =
        Ash.create!(
          Backfill.Resources.TenantConnection,
          %{
            connector: "test",
            connection_id: "test_#{System.unique_integer([:positive])}",
            label: "Test Connection",
            enabled: true,
            config: %{}
          },
          tenant: tenant.id
        )

      %{tenant: tenant, connection: connection}
    end

    test "persists purchase order document and version", %{
      tenant: tenant,
      connection: connection
    } do
      params = valid_payload(connection.id)

      assert {:ok, result} =
               Reactor.run(PurchaseOrderReactor, %{tenant: tenant, payload: params})

      assert result.document_type == "purchase_order"
      assert result.document_id != nil
      assert result.document_version_id != nil
      assert result.payload_hash != nil

      version = TenantRecords.get!(tenant.id, CanonicalVersion, result.document_version_id)
      assert version.latest
      assert version.document_type == "purchase_order"
    end

    test "is idempotent on identical payloads", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, first} =
               Reactor.run(PurchaseOrderReactor, %{tenant: tenant, payload: params})

      assert {:ok, second} =
               Reactor.run(PurchaseOrderReactor, %{tenant: tenant, payload: params})

      assert first.document_id == second.document_id
      assert first.document_version_id == second.document_version_id
      assert first.payload_hash == second.payload_hash

      # Only one version should exist
      versions =
        CanonicalVersion
        |> Ash.Query.filter(document_id == ^first.document_id)
        |> Ash.read!(tenant: tenant.id)

      assert length(versions) == 1
    end

    test "creates new version when payload changes", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, first} =
               Reactor.run(PurchaseOrderReactor, %{tenant: tenant, payload: params})

      # Update the total amount
      updated_params = Map.put(params, "total_amount", "2000.00")

      assert {:ok, second} =
               Reactor.run(PurchaseOrderReactor, %{tenant: tenant, payload: updated_params})

      # Same document, different version
      assert first.document_id == second.document_id
      refute first.document_version_id == second.document_version_id

      # Two versions should exist
      versions =
        CanonicalVersion
        |> Ash.Query.filter(document_id == ^first.document_id)
        |> Ash.read!(tenant: tenant.id)

      assert length(versions) == 2

      # Check versioning chain
      first_version = TenantRecords.get!(tenant.id, CanonicalVersion, first.document_version_id)
      second_version = TenantRecords.get!(tenant.id, CanonicalVersion, second.document_version_id)

      assert second_version.parent_version_id == first_version.id
      refute first_version.latest
      assert second_version.latest
    end

    test "returns validation errors for invalid payloads", %{tenant: tenant} do
      # Missing required fields
      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(PurchaseOrderReactor, %{tenant: tenant, payload: %{}})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "returns validation errors for missing currency", %{
      tenant: tenant,
      connection: connection
    } do
      params = valid_payload(connection.id) |> Map.delete("currency")

      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(PurchaseOrderReactor, %{tenant: tenant, payload: params})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "enqueues RunPoliciesWorker after persisting", %{
      tenant: tenant,
      connection: connection
    } do
      params = valid_payload(connection.id)

      assert {:ok, result} =
               Reactor.run(PurchaseOrderReactor, %{tenant: tenant, payload: params})

      # Check that a job was enqueued
      jobs = all_enqueued(worker: Backfill.Workers.RunPoliciesWorker)
      assert length(jobs) == 1

      job = hd(jobs)
      assert job.args["version_id"] == result.document_version_id
      assert job.args["tenant_id"] == tenant.id
    end

    test "resolves vendor_id from UUID", %{
      tenant: tenant,
      connection: connection
    } do
      {:ok, vendor} =
        Backfill.Domains.Ledger.create_canonical_vendor(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "vendor_po_reactor_test",
            name: "PO Reactor Test Vendor"
          },
          tenant: tenant.id
        )

      params =
        valid_payload(connection.id)
        |> Map.put("vendor_id", vendor.id)

      assert {:ok, result} =
               Reactor.run(PurchaseOrderReactor, %{tenant: tenant, payload: params})

      po = Ash.get!(PurchaseOrder, result.document_id, tenant: tenant.id)
      assert po.vendor_id == vendor.id
    end

    test "resolves vendor_id from name", %{
      tenant: tenant,
      connection: connection
    } do
      {:ok, vendor} =
        Backfill.Domains.Ledger.create_canonical_vendor(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "vendor_po_name_resolve",
            name: "PO Name Resolve Vendor"
          },
          tenant: tenant.id
        )

      params =
        valid_payload(connection.id)
        |> Map.put("vendor_id", "PO Name Resolve Vendor")

      assert {:ok, result} =
               Reactor.run(PurchaseOrderReactor, %{tenant: tenant, payload: params})

      po = Ash.get!(PurchaseOrder, result.document_id, tenant: tenant.id)
      assert po.vendor_id == vendor.id
    end
  end

  defp valid_payload(connection_id) do
    %{
      "po_id" => "po_#{System.unique_integer([:positive])}",
      "connection_id" => connection_id,
      "currency" => "USD",
      "total_amount" => "1000.00",
      "status" => "open",
      "document_number" => "PO-001",
      # Use fixed timestamp for deterministic hashing
      "issued_at" => ~U[2025-01-01 12:00:00Z]
    }
  end
end
