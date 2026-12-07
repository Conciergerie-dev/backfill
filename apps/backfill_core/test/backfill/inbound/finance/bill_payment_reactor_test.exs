# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.BillPaymentReactorTest do
  use Backfill.DataCase, async: true
  use Oban.Testing, repo: Backfill.Repo

  alias Ash
  alias Backfill.Inbound.Finance.BillPaymentReactor
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.BillPayment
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

    test "persists bill payment document and version", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, result} = Reactor.run(BillPaymentReactor, %{tenant: tenant, payload: params})

      assert result.document_type == "bill_payment"
      assert result.document_id != nil
      assert result.document_version_id != nil
      assert result.payload_hash != nil

      version = TenantRecords.get!(tenant.id, CanonicalVersion, result.document_version_id)
      assert version.latest
      assert version.document_type == "bill_payment"
    end

    test "is idempotent on identical payloads", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, first} = Reactor.run(BillPaymentReactor, %{tenant: tenant, payload: params})
      assert {:ok, second} = Reactor.run(BillPaymentReactor, %{tenant: tenant, payload: params})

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

      assert {:ok, first} = Reactor.run(BillPaymentReactor, %{tenant: tenant, payload: params})

      # Update the amount
      updated_params = Map.put(params, "amount", "500.00")

      assert {:ok, second} =
               Reactor.run(BillPaymentReactor, %{tenant: tenant, payload: updated_params})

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
               Reactor.run(BillPaymentReactor, %{tenant: tenant, payload: %{}})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "returns validation errors for missing amount", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id) |> Map.delete("amount")

      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(BillPaymentReactor, %{tenant: tenant, payload: params})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "enqueues RunPoliciesWorker after persisting", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, result} = Reactor.run(BillPaymentReactor, %{tenant: tenant, payload: params})

      # Check that a job was enqueued
      jobs = all_enqueued(worker: Backfill.Workers.RunPoliciesWorker)
      assert length(jobs) == 1

      job = hd(jobs)
      assert job.args["version_id"] == result.document_version_id
      assert job.args["tenant_id"] == tenant.id
    end

    test "persists vendor_id and bill_id correctly", %{tenant: tenant, connection: connection} do
      params =
        valid_payload(connection.id)
        |> Map.merge(%{
          "bill_id" => "bill_12345",
          "payment_number" => "PAY-12345",
          "approval_status" => "pending_approval"
        })

      assert {:ok, result} = Reactor.run(BillPaymentReactor, %{tenant: tenant, payload: params})

      bill_payment = Ash.get!(BillPayment, result.document_id, tenant: tenant.id)
      assert bill_payment.vendor_id == "vendor_001"
      assert bill_payment.bill_id == "bill_12345"
      assert bill_payment.payment_number == "PAY-12345"
      assert bill_payment.approval_status == :pending_approval
      assert bill_payment.payment_method_type == "ach"
      assert bill_payment.payment_method_details["network"] == "same_day"
    end

    test "persists document-level 1099 fields", %{tenant: tenant, connection: connection} do
      params =
        connection.id
        |> valid_payload()
        |> Map.merge(%{"is_1099_eligible" => true, "form_1099_type" => "1099-NEC"})

      assert {:ok, result} = Reactor.run(BillPaymentReactor, %{tenant: tenant, payload: params})

      bill_payment = Ash.get!(BillPayment, result.document_id, tenant: tenant.id)
      version = TenantRecords.get!(tenant.id, CanonicalVersion, result.document_version_id)

      assert bill_payment.is_1099_eligible
      assert bill_payment.form_1099_type == "1099-NEC"
      assert version.payload["is_1099_eligible"] == true
      assert version.payload["form_1099_type"] == "1099-NEC"
    end
  end

  defp valid_payload(connection_id) do
    %{
      "payment_id" => "bp_#{System.unique_integer([:positive])}",
      "connection_id" => connection_id,
      "vendor_id" => "vendor_001",
      "amount" => "250.00",
      "currency" => "USD",
      "payment_method" => "ach",
      "payment_method_details" => %{"network" => "same_day"},
      "status" => "completed",
      # Use fixed date for deterministic hashing
      "payment_date" => ~D[2025-01-01]
    }
  end
end
