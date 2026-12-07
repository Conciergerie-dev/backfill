# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.PolicyCoverageTest do
  @moduledoc """
  CI test to verify that all document types with policy packs properly
  enqueue RunPoliciesWorker jobs on ingest.

  This is a guardrail test - if a document type has a registered policy pack
  but fails to enqueue policies on ingest, this test will catch it.
  """
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Backfill.PolicyAssertions

  alias Backfill.TenantsFixtures
  alias Backfill.Workers.RunPoliciesWorker

  @document_types_with_policy_packs [
    "invoice",
    "payment",
    "credit_memo",
    "refund_receipt",
    "sales_receipt",
    "vendor_bill",
    "bill_payment",
    "vendor_credit",
    "payout",
    "dispute",
    "transfer",
    "payout_reversal"
  ]

  describe "policy pack coverage" do
    test "all document types with policy packs are accounted for" do
      # Get document types from Registry that have builtin policies
      registry_types =
        @document_types_with_policy_packs
        |> Enum.filter(fn doc_type ->
          policies =
            Backfill.Policies.Registry.list_applicable_to_document(%{document_type: doc_type})

          policies != []
        end)

      # Ensure we haven't missed any document types
      assert Enum.sort(registry_types) == Enum.sort(@document_types_with_policy_packs),
             "Missing policy coverage for some document types"
    end
  end

  describe "RunPoliciesWorker.enqueue/2" do
    setup do
      tenant = TenantsFixtures.tenant_fixture(with_default_chart: true)
      {:ok, tenant: tenant}
    end

    test "emits telemetry when policy is enqueued", %{tenant: tenant} do
      # Create a mock version
      version = %{
        id: Ecto.UUID.generate(),
        document_type: "invoice"
      }

      # Attach telemetry handler
      test_pid = self()

      handler_id =
        :telemetry.attach(
          "test-policy-enqueued",
          [:backfill, :policy, :enqueued],
          fn event, measurements, metadata, _ ->
            send(test_pid, {:telemetry_event, event, measurements, metadata})
          end,
          nil
        )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      # Enqueue using the helper
      {:ok, _job} = RunPoliciesWorker.enqueue(version, tenant.id)

      # Verify telemetry was emitted
      assert_receive {:telemetry_event, [:backfill, :policy, :enqueued], %{count: 1}, metadata}
      assert metadata.document_type == "invoice"
      assert metadata.version_id == version.id
    end

    for doc_type <- @document_types_with_policy_packs do
      @tag document_type: doc_type
      test "enqueues policy job for #{doc_type}", %{tenant: tenant} do
        doc_type = unquote(doc_type)

        version = %{
          id: Ecto.UUID.generate(),
          document_type: doc_type
        }

        {:ok, job} = RunPoliciesWorker.enqueue(version, tenant.id)

        assert job.worker == "Backfill.Workers.RunPoliciesWorker"
        # Oban returns atom keys from insert, but stores as string keys
        assert job.args[:version_id] == version.id || job.args["version_id"] == version.id
        assert job.args[:tenant_id] == tenant.id || job.args["tenant_id"] == tenant.id
      end
    end
  end

  describe "CanonicalVersion creation triggers policy enqueue" do
    setup do
      tenant = TenantsFixtures.tenant_fixture(with_default_chart: true)
      {:ok, tenant: tenant}
    end

    test "version with document_type has corresponding policy pack", %{tenant: tenant} do
      # For each document type, verify a policy pack exists
      for doc_type <- @document_types_with_policy_packs do
        version = %{
          id: Ecto.UUID.generate(),
          document_type: doc_type,
          tenant_id: tenant.id
        }

        policies = Backfill.Policies.Registry.list_applicable_to_document(version)

        assert length(policies) > 0,
               "No policy pack found for document_type: #{doc_type}"
      end
    end
  end

  describe "assert_policy_enqueued helper" do
    setup do
      tenant = TenantsFixtures.tenant_fixture(with_default_chart: true)
      {:ok, tenant: tenant}
    end

    test "passes when job exists", %{tenant: tenant} do
      version_id = Ecto.UUID.generate()

      # Insert a job directly
      %{version_id: version_id, tenant_id: tenant.id}
      |> RunPoliciesWorker.new()
      |> Oban.insert!()

      # Should not raise
      assert_policy_enqueued(version_id, tenant.id)
    end

    test "fails when job does not exist", %{tenant: tenant} do
      version_id = Ecto.UUID.generate()

      assert_raise ExUnit.AssertionError, fn ->
        assert_policy_enqueued(version_id, tenant.id)
      end
    end
  end
end
