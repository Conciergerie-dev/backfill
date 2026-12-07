# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.RefundReceiptReactorTest do
  use Backfill.DataCase, async: true
  use Oban.Testing, repo: Backfill.Repo

  alias Ash
  alias Backfill.Inbound.Finance.RefundReceiptReactor
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.RefundReceipt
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
               Reactor.run(RefundReceiptReactor, %{tenant: tenant, payload: params})

      assert result.document_type == "refund_receipt"
      assert result.document_id != nil
      assert result.document_version_id != nil
      assert result.payload_hash != nil

      version = TenantRecords.get!(tenant.id, CanonicalVersion, result.document_version_id)
      assert version.latest
      assert version.document_type == "refund_receipt"
    end

    test "is idempotent on identical payloads", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, first} = Reactor.run(RefundReceiptReactor, %{tenant: tenant, payload: params})

      assert {:ok, second} =
               Reactor.run(RefundReceiptReactor, %{tenant: tenant, payload: params})

      assert first.document_id == second.document_id
      assert first.document_version_id == second.document_version_id
      assert first.payload_hash == second.payload_hash

      assert TenantRecords.count(tenant.id, CanonicalVersion) == 1
    end

    test "creates new version when payload changes", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, first} = Reactor.run(RefundReceiptReactor, %{tenant: tenant, payload: params})

      updated_params = Map.put(params, "total_amount", "200.00")

      assert {:ok, second} =
               Reactor.run(RefundReceiptReactor, %{tenant: tenant, payload: updated_params})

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
               Reactor.run(RefundReceiptReactor, %{tenant: tenant, payload: %{}})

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
               Reactor.run(RefundReceiptReactor, %{tenant: tenant, payload: params})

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
               Reactor.run(RefundReceiptReactor, %{tenant: tenant, payload: params})

      jobs = all_enqueued(worker: Backfill.Workers.RunPoliciesWorker)
      assert length(jobs) == 1

      job = hd(jobs)
      assert job.args["version_id"] == result.document_version_id
      assert job.args["tenant_id"] == tenant.id
    end

    test "persists domain-specific fields", %{tenant: tenant, connection: connection} do
      params =
        valid_payload(connection.id)
        |> Map.merge(%{
          "payment_id" => "pmt_refunded_123",
          "charge_id" => "ch_original_456",
          "reason" => "customer_request"
        })

      assert {:ok, result} =
               Reactor.run(RefundReceiptReactor, %{tenant: tenant, payload: params})

      version = TenantRecords.get!(tenant.id, CanonicalVersion, result.document_version_id)
      assert version.payload["payment_id"] == "pmt_refunded_123"
      assert version.payload["charge_id"] == "ch_original_456"
      assert version.payload["reason"] == "customer_request"
    end

    test "persists explicit normalized accounting dates", %{
      tenant: tenant,
      connection: connection
    } do
      params =
        valid_payload(connection.id)
        |> Map.merge(%{
          "document_date" => "2026-04-02",
          "effective_date" => "2026-04-03",
          "refund_date" => "2026-04-01T12:00:00Z"
        })

      assert {:ok, result} =
               Reactor.run(RefundReceiptReactor, %{tenant: tenant, payload: params})

      document = Ash.get!(RefundReceipt, result.document_id, tenant: tenant.id)
      version = TenantRecords.get!(tenant.id, CanonicalVersion, result.document_version_id)

      assert document.document_date == ~D[2026-04-02]
      assert document.effective_date == ~D[2026-04-03]
      assert DateTime.to_date(document.refund_date) == ~D[2026-04-01]
      assert version.payload["document_date"] == "2026-04-02"
      assert version.payload["effective_date"] == "2026-04-03"
      assert version.payload["refund_date"] == "2026-04-01T12:00:00Z"
    end
  end

  defp valid_payload(connection_id) do
    %{
      "refund_id" => "ref_#{System.unique_integer()}",
      "connection_id" => connection_id,
      "currency" => "USD",
      "total_amount" => "100.00",
      # Use a fixed timestamp for deterministic hashing in idempotency tests
      "refund_date" => "2025-01-01T12:00:00Z"
    }
  end
end
