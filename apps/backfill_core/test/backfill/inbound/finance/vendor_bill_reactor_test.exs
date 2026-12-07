# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.VendorBillReactorTest do
  use Backfill.DataCase, async: true
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query

  alias Ash
  alias Backfill.Inbound.Finance.VendorBillReactor
  alias Backfill.Resources.{CanonicalVersion, DocumentLine}
  alias Backfill.Resources.Finance.VendorBill
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords
  alias Reactor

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

    test "persists document and version", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, result} =
               Reactor.run(VendorBillReactor, %{tenant: tenant, payload: params})

      assert result.document_type == "vendor_bill"
      assert result.document_id != nil
      assert result.document_version_id != nil
      assert result.payload_hash != nil

      version = TenantRecords.get!(tenant.id, CanonicalVersion, result.document_version_id)
      assert version.latest
      assert version.document_type == "vendor_bill"
    end

    test "persists explicit workflow and normalized accounting dates", %{
      tenant: tenant,
      connection: connection
    } do
      params =
        connection.id
        |> valid_payload()
        |> Map.merge(%{
          "status" => "draft",
          "approval_status" => "pending_approval",
          "bill_date" => "2026-04-01",
          "document_date" => "2026-04-02",
          "effective_date" => "2026-04-03"
        })

      assert {:ok, result} =
               Reactor.run(VendorBillReactor, %{tenant: tenant, payload: params})

      bill = Ash.get!(VendorBill, result.document_id, tenant: tenant.id)
      version = TenantRecords.get!(tenant.id, CanonicalVersion, result.document_version_id)

      assert bill.approval_status == :pending_approval
      assert bill.bill_date == ~D[2026-04-01]
      assert bill.document_date == ~D[2026-04-02]
      assert bill.effective_date == ~D[2026-04-03]
      assert version.payload["status"] == "draft"
      assert version.payload["approval_status"] == "pending_approval"
      assert version.payload["bill_date"] == "2026-04-01"
      assert version.payload["document_date"] == "2026-04-02"
      assert version.payload["effective_date"] == "2026-04-03"
    end

    test "persists document-level 1099 fields", %{tenant: tenant, connection: connection} do
      params =
        connection.id
        |> valid_payload()
        |> Map.merge(%{"is_1099_eligible" => true, "form_1099_type" => "1099-NEC"})

      assert {:ok, result} =
               Reactor.run(VendorBillReactor, %{tenant: tenant, payload: params})

      bill = Ash.get!(VendorBill, result.document_id, tenant: tenant.id)
      version = TenantRecords.get!(tenant.id, CanonicalVersion, result.document_version_id)

      assert bill.is_1099_eligible
      assert bill.form_1099_type == "1099-NEC"
      assert version.payload["is_1099_eligible"] == true
      assert version.payload["form_1099_type"] == "1099-NEC"
    end

    test "is idempotent on identical payloads", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, first} = Reactor.run(VendorBillReactor, %{tenant: tenant, payload: params})
      assert {:ok, second} = Reactor.run(VendorBillReactor, %{tenant: tenant, payload: params})

      assert first.document_id == second.document_id
      assert first.document_version_id == second.document_version_id
      assert first.payload_hash == second.payload_hash

      assert TenantRecords.count(tenant.id, CanonicalVersion) == 1
    end

    test "creates new version when payload changes", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, first} = Reactor.run(VendorBillReactor, %{tenant: tenant, payload: params})

      updated_params = Map.put(params, "total_amount", "200.00")

      assert {:ok, second} =
               Reactor.run(VendorBillReactor, %{tenant: tenant, payload: updated_params})

      assert first.document_id == second.document_id
      refute first.document_version_id == second.document_version_id

      assert TenantRecords.count(tenant.id, CanonicalVersion) == 2

      first_version = TenantRecords.get!(tenant.id, CanonicalVersion, first.document_version_id)
      second_version = TenantRecords.get!(tenant.id, CanonicalVersion, second.document_version_id)

      assert second_version.parent_version_id == first_version.id
      refute first_version.latest
      assert second_version.latest
    end

    test "returns validation errors for empty payload", %{tenant: tenant} do
      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(VendorBillReactor, %{tenant: tenant, payload: %{}})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "returns validation errors for missing vendor_id", %{
      tenant: tenant,
      connection: connection
    } do
      params = valid_payload(connection.id) |> Map.delete("vendor_id")

      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(VendorBillReactor, %{tenant: tenant, payload: params})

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
               Reactor.run(VendorBillReactor, %{tenant: tenant, payload: params})

      jobs = all_enqueued(worker: Backfill.Workers.RunPoliciesWorker)
      assert length(jobs) == 1

      job = hd(jobs)
      assert job.args["version_id"] == result.document_version_id
      assert job.args["tenant_id"] == tenant.id
    end

    test "persists zero document lines", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, result} =
               Reactor.run(VendorBillReactor, %{tenant: tenant, payload: params})

      lines =
        DocumentLine
        |> where([l], l.version_id == ^result.document_version_id)
        |> then(&TenantRecords.all(tenant.id, &1))

      assert lines == []
    end
  end

  defp valid_payload(connection_id) do
    %{
      "bill_id" => "bill_#{System.unique_integer()}",
      "connection_id" => connection_id,
      "vendor_id" => "vnd_#{System.unique_integer([:positive])}",
      "currency" => "USD",
      "total_amount" => "100.00",
      # Use a fixed date for deterministic hashing in idempotency tests
      "bill_date" => "2025-01-01"
    }
  end
end
