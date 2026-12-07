# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.PaymentReactorTest do
  use Backfill.DataCase, async: true
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query

  alias Ash
  alias Backfill.Inbound.Finance.PaymentReactor
  alias Backfill.Resources.{CanonicalMutation, CanonicalVersion}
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

    test "registration alone preserves the legacy payment document and version path", %{
      tenant: tenant,
      connection: connection
    } do
      params = valid_payload(connection.id)

      assert {:ok, result} = Reactor.run(PaymentReactor, %{tenant: tenant, payload: params})

      assert result.document_type == "payment"
      assert result.document_id != nil
      assert result.document_version_id != nil
      assert result.payload_hash != nil

      version = TenantRecords.get!(tenant.id, CanonicalVersion, result.document_version_id)
      assert version.latest
      assert version.document_type == "payment"

      mutations = where(CanonicalMutation, document_id: ^result.document_id)
      assert TenantRecords.count(tenant.id, mutations) == 0
    end

    test "is idempotent on identical payloads", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, first} = Reactor.run(PaymentReactor, %{tenant: tenant, payload: params})
      assert {:ok, second} = Reactor.run(PaymentReactor, %{tenant: tenant, payload: params})

      assert first.document_id == second.document_id
      assert first.document_version_id == second.document_version_id
      assert first.payload_hash == second.payload_hash

      # Only one version should exist
      assert version_count(tenant.id, first.document_id) == 1
    end

    test "legacy ingress retains second-granularity timestamp hashing", %{
      tenant: tenant,
      connection: connection
    } do
      params =
        connection.id
        |> valid_payload()
        |> Map.put("occurred_at", ~U[2025-01-01 12:00:00.123456Z])

      assert {:ok, first} = Reactor.run(PaymentReactor, %{tenant: tenant, payload: params})
      assert {:ok, second} = Reactor.run(PaymentReactor, %{tenant: tenant, payload: params})

      assert first.document_version_id == second.document_version_id

      version = TenantRecords.get!(tenant.id, CanonicalVersion, first.document_version_id)
      assert version.payload["occurred_at"] == "2025-01-01T12:00:00Z"
      assert version_count(tenant.id, first.document_id) == 1
    end

    test "creates new version when payload changes", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, first} = Reactor.run(PaymentReactor, %{tenant: tenant, payload: params})

      # Update the amount
      updated_params = Map.put(params, "amount", "200.00")

      assert {:ok, second} =
               Reactor.run(PaymentReactor, %{tenant: tenant, payload: updated_params})

      # Same document, different version
      assert first.document_id == second.document_id
      refute first.document_version_id == second.document_version_id

      # Two versions should exist
      assert version_count(tenant.id, first.document_id) == 2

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
               Reactor.run(PaymentReactor, %{tenant: tenant, payload: %{}})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "returns validation errors for missing amount", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id) |> Map.delete("amount")

      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(PaymentReactor, %{tenant: tenant, payload: params})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "returns validation errors when connection_id not provided", %{tenant: tenant} do
      params =
        %{
          "payment_id" => "pmt_#{System.unique_integer()}",
          "amount" => "100.00",
          "currency" => "USD",
          "status" => "completed"
        }

      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(PaymentReactor, %{tenant: tenant, payload: params})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "enqueues RunPoliciesWorker after persisting", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, result} = Reactor.run(PaymentReactor, %{tenant: tenant, payload: params})

      # Check that a job was enqueued
      jobs =
        all_enqueued(worker: Backfill.Workers.RunPoliciesWorker)
        |> Enum.filter(
          &(&1.args["tenant_id"] == tenant.id and
              &1.args["version_id"] == result.document_version_id)
        )

      assert length(jobs) == 1

      job = hd(jobs)
      assert job.args["version_id"] == result.document_version_id
      assert job.args["tenant_id"] == tenant.id
    end
  end

  defp valid_payload(connection_id) do
    %{
      "payment_id" => "pmt_#{System.unique_integer()}",
      "connection_id" => connection_id,
      "amount" => "100.00",
      "currency" => "USD",
      "status" => "completed",
      "payment_method" => "credit_card",
      # Use fixed timestamp for deterministic hashing in idempotency tests
      "occurred_at" => ~U[2025-01-01 12:00:00Z]
    }
  end

  defp version_count(tenant_id, document_id) do
    TenantRecords.count(tenant_id, where(CanonicalVersion, document_id: ^document_id))
  end
end
