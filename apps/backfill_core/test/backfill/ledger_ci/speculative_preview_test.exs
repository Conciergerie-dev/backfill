# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.SpeculativePreviewTest do
  use Backfill.DataCase, async: true

  alias Backfill.Actor
  alias Backfill.Domains.Platform
  alias Backfill.LedgerCI.SpeculativePreview
  alias Backfill.Resources.{CanonicalVersion, PolicyRun}
  alias Backfill.Resources.Finance.JournalEntry
  alias Backfill.Test.TenantRecords

  defmodule Policy do
    def execute(version, config) do
      amount = version.total_amount

      {:ok,
       %{
         entry: %{entry_date: version.document_date, functional_currency: "USD"},
         lines: [
           %{
             account_id: config.account_ids.cash,
             debit_amount: amount,
             credit_amount: nil,
             functional_currency: "USD",
             transaction_currency: "USD",
             transaction_debit_amount: amount,
             transaction_credit_amount: nil,
             functional_debit_amount: amount,
             functional_credit_amount: nil,
             valuation_basis: :current
           },
           %{
             account_id: config.account_ids.revenue,
             debit_amount: nil,
             credit_amount: amount,
             functional_currency: "USD",
             transaction_currency: "USD",
             transaction_debit_amount: nil,
             transaction_credit_amount: amount,
             functional_debit_amount: nil,
             functional_credit_amount: amount,
             valuation_basis: :current
           }
         ]
       }}
    end
  end

  test "returns a speculative planner result with no evidence or approval handle" do
    version = %{
      id: "30000000-0000-0000-0000-000000000001",
      tenant_id: "10000000-0000-0000-0000-000000000001",
      document_id: "20000000-0000-0000-0000-000000000001",
      document_type: "finance.invoice",
      document_date: ~D[2026-07-18],
      effective_date: ~D[2026-07-18],
      currency: "USD",
      total_amount: Decimal.new("100.00"),
      payload: %{"approval_status" => "approved"},
      payload_hash: "candidate-hash"
    }

    bundle = %{
      policy_meta: %{
        id: "40000000-0000-0000-0000-000000000001",
        module: Policy,
        priority: 100,
        exclusive: false
      },
      execution_config: %{
        account_ids: %{
          cash: "50000000-0000-0000-0000-000000000001",
          revenue: "50000000-0000-0000-0000-000000000002"
        },
        tenant_id: version.tenant_id,
        functional_currency: "USD",
        currency_capability: :single_currency,
        exchange_rates: [],
        dimension_definitions: [],
        posting_mode: :auto_post,
        period_lock: %{
          books_closed_through: ~D[2026-06-30],
          closing_date_enforcement: :strict
        }
      },
      manifest: %{
        schema_version: 1,
        composite_hash: "manifest-a",
        config_hash: "config-a",
        code_hash: "code-a",
        clock_hash: "clock-a",
        config_component: %{
          period_lock: %{
            books_closed_through: ~D[2026-06-30],
            closing_date_enforcement: :strict
          },
          posting_rules: [],
          item_account_assignments: [],
          exchange_rates: [],
          policy: %{posting_mode: :auto_post}
        },
        code_component: %{policy_module: %{name: inspect(Policy), digest: "test"}}
      }
    }

    assert {:ok, result} =
             SpeculativePreview.preview_prepared(version, bundle, [], [],
               base_version_id: "30000000-0000-0000-0000-000000000000"
             )

    assert result.kind == :speculative
    refute result.certified?
    refute result.approvable?
    assert result.plan.status == :planned
    assert length(result.plan.entries_created) == 1

    # Runner scheduling affects latency, so benchmarks measure the timing threshold.
    assert is_float(result.planner_latency_ms)
    assert result.planner_latency_ms >= 0

    result_fields = Map.from_struct(result)
    refute Map.has_key?(result_fields, :evidence_id)
    refute Map.has_key?(result_fields, :evidence_hash)
    refute Map.has_key?(result_fields, :approval_id)
  end

  test "actor-authorized preview loads current state and persists nothing" do
    tenant_id = Ecto.UUID.generate()
    actor = Actor.system()

    Platform.create_tenant!(
      %{
        id: tenant_id,
        name: "Speculative Preview Test",
        slug: "speculative-preview-#{System.unique_integer([:positive])}"
      },
      tenant: tenant_id,
      actor: actor
    )

    base_version =
      CanonicalVersion
      |> Ash.Changeset.for_create(
        :create,
        %{
          id: Ecto.UUID.generate(),
          tenant_id: tenant_id,
          document_id: Ecto.UUID.generate(),
          document_type: "finance.invoice",
          currency: "USD",
          total_amount: Decimal.new("100.00"),
          document_date: ~D[2026-07-18],
          effective_date: ~D[2026-07-18],
          recorded_at: ~U[2026-07-18 12:00:00Z],
          payload_hash: "base-version-hash",
          payload: %{"approval_status" => "approved", "lines" => []}
        },
        actor: actor
      )
      |> Ash.create!(tenant: tenant_id)

    before_counts = persisted_counts(tenant_id)
    assert before_counts == {1, 0, 0}

    account_id = Ecto.UUID.generate()

    candidate_config = %{
      "account_map" => %{
        "ar" => %{"id" => account_id},
        "revenue" => %{"id" => Ecto.UUID.generate()}
      },
      "dimension_definitions" => [],
      "exchange_rates" => [],
      "item_account_assignments" => [],
      "period_lock" => %{
        "books_closed_through" => nil,
        "closing_date_enforcement" => "hard_block"
      },
      "policy" => %{
        "id" => "a1b2c3d4-e5f6-4a5b-8c9d-0e1f2a3b4c5d",
        "policy_config" => %{},
        "posting_mode" => "auto_post"
      },
      "posting_rules" => [],
      "tenant_settings" => %{
        "currency_capability" => "single_currency",
        "functional_currency" => "USD",
        "posting_mode" => "auto_post"
      }
    }

    assert {:ok, result} =
             SpeculativePreview.preview(
               %{
                 base_version_id: base_version.id,
                 transaction_patch: %{"total_amount" => "125.00"},
                 candidate_config: candidate_config
               },
               tenant: tenant_id,
               actor: actor
             )

    assert result.kind == :speculative
    assert result.base_version_id == base_version.id
    assert result.hypothetical_version_id != base_version.id

    assert persisted_counts(tenant_id) == before_counts
  end

  defp persisted_counts(tenant_id) do
    {TenantRecords.count(tenant_id, CanonicalVersion), TenantRecords.count(tenant_id, PolicyRun),
     TenantRecords.count(tenant_id, JournalEntry)}
  end
end
