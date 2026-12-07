# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.PaymentTest do
  use ExUnit.Case, async: true

  alias Backfill.Provenance.Codecs.Payment
  alias Backfill.Provenance.{Digest, HookExecutionEvidence}

  @account_id "10000000-0000-0000-0000-000000000001"
  @tenant_id "20000000-0000-0000-0000-000000000001"

  test "retains only authenticated replayable command versions" do
    assert Payment.id() == "finance.payment"
    assert Payment.retained_versions() == [1, 2, 3, 4]
    assert Payment.replayable_versions() == [1, 2, 3, 4]
    assert Payment.authenticated_versions() == [1, 2, 3, 4]
    assert Payment.semantic_actions() == [:complete, :void, :delete, :link_to_payout]
  end

  test "normalizes numeric, temporal, metadata, and allocation order equivalently" do
    first =
      payload(%{
        "amount" => "100.00",
        "occurred_at" => "2026-07-26T01:02:03Z",
        "metadata" => %{},
        "allocations" => [
          allocation("allocation-b", "2.00"),
          allocation("allocation-a", Decimal.new("98.0"))
        ]
      })

    second =
      payload(%{
        "amount" => Decimal.new("100"),
        "occurred_at" => ~U[2026-07-26 01:02:03.000000Z],
        "metadata" => %{},
        "allocations" => [
          allocation("allocation-a", "98.000"),
          allocation("allocation-b", Decimal.new("2"))
        ]
      })

    normalized = Payment.normalize_payload(first)

    assert Enum.map(normalized["allocations"], & &1["allocation_id"]) == [
             "allocation-a",
             "allocation-b"
           ]

    assert Payment.content_hash(%{document_type: Payment.id(), payload: first}) ==
             Payment.content_hash(%{document_type: Payment.id(), payload: second})
  end

  test "strips only the documented origin envelope" do
    origin_a =
      payload(%{
        "metadata" => %{
          "backfill" => %{"provenance" => %{"provider_event_id" => "event-a"}},
          "business_class" => "operating"
        }
      })

    origin_b =
      payload(%{
        "metadata" => %{
          "backfill" => %{"provenance" => %{"provider_event_id" => "event-b"}},
          "business_class" => "operating"
        }
      })

    assert Payment.content_hash(%{document_type: Payment.id(), payload: origin_a}) ==
             Payment.content_hash(%{document_type: Payment.id(), payload: origin_b})

    refute Payment.content_hash(%{document_type: Payment.id(), payload: origin_a}) ==
             Payment.content_hash(%{
               document_type: Payment.id(),
               payload: put_in(origin_b, ["metadata", "business_class"], "financing")
             })
  end

  test "uses UUID account authority and never promotes an account code" do
    command =
      Payment.build!(
        payload(%{
          "deposit_to_account_id" => @account_id,
          "deposit_to_account_code" => nil
        }),
        nil,
        runtime_dependencies: dependencies(:create, accounts: [account_read(@account_id)])
      )

    assert command["payload"]["deposit_to_account_id"] == @account_id

    assert {:conflict_required, "payment_dependency_verification_required"} =
             Payment.classify(command)

    assert_raise ArgumentError, "payment_deposit_account_id_required", fn ->
      Payment.build!(
        payload(%{"deposit_to_account_id" => nil, "deposit_to_account_code" => "1000"}),
        nil,
        runtime_dependencies: dependencies(:create)
      )
    end
  end

  test "requires immutable unique allocation identity and ignores input order" do
    deps = dependencies(:create)

    command =
      Payment.build!(
        payload(%{
          "allocations" => [
            allocation("allocation-b", "25"),
            allocation("allocation-a", "75")
          ]
        }),
        nil,
        runtime_dependencies: deps
      )

    retry =
      Payment.retry_command!(
        command["codec_version"],
        command,
        payload(%{
          "allocations" => [
            allocation("allocation-a", "75.00"),
            allocation("allocation-b", "25.0")
          ]
        })
      )

    assert retry["input_payload"] == command["input_payload"]

    assert_raise ArgumentError, "payment_allocation_id_required", fn ->
      Payment.build!(
        payload(%{
          "allocations" => [Map.delete(allocation("allocation-a", "100"), "allocation_id")]
        }),
        nil,
        runtime_dependencies: deps
      )
    end

    assert_raise ArgumentError, "payment_allocation_id_duplicate", fn ->
      Payment.build!(
        payload(%{
          "allocations" => [
            allocation("duplicate", "50"),
            allocation("duplicate", "50")
          ]
        }),
        nil,
        runtime_dependencies: deps
      )
    end
  end

  test "rejects conflicting header and allocation Invoice references without rewriting content" do
    conflicting =
      payload(%{
        "invoice_id" => "invoice-header",
        "allocations" => [
          Map.put(allocation("allocation-a", "100"), "invoice_id", "invoice-allocation")
        ]
      })

    assert Payment.normalize_payload(conflicting)["invoice_id"] == "invoice-header"

    assert_raise ArgumentError, "payment_allocation_invoice_reference_conflict", fn ->
      Payment.build!(conflicting, nil, runtime_dependencies: dependencies(:create))
    end

    multi_invoice =
      payload(%{
        "invoice_id" => nil,
        "allocations" => [
          Map.put(allocation("allocation-a", "50"), "invoice_id", "invoice-a"),
          Map.put(allocation("allocation-b", "50"), "invoice_id", "invoice-b")
        ]
      })

    command =
      Payment.build!(multi_invoice, nil, runtime_dependencies: dependencies(:create))

    assert command["payload"]["invoice_id"] == nil
  end

  test "requires authoritative UUIDs for operational-adjustment accounts" do
    adjustment = operational_adjustment(@account_id)

    command =
      Payment.build!(
        payload(%{
          "allocations" => [
            Map.put(allocation("allocation-a", "100"), "operational_adjustments", [adjustment])
          ]
        }),
        nil,
        runtime_dependencies: dependencies(:create, accounts: [account_read(@account_id)])
      )

    assert {:conflict_required, "payment_dependency_verification_required"} =
             Payment.classify(command)

    assert_raise ArgumentError, "payment_adjustment_account_id_required", fn ->
      Payment.build!(
        payload(%{
          "allocations" => [
            Map.put(allocation("allocation-a", "100"), "operational_adjustments", [
              Map.put(adjustment, "account_id", nil)
            ])
          ]
        }),
        nil,
        runtime_dependencies: dependencies(:create)
      )
    end

    assert_raise ArgumentError, "payment_adjustment_account_id_invalid", fn ->
      Payment.build!(
        payload(%{
          "allocations" => [
            Map.put(allocation("allocation-a", "100"), "operational_adjustments", [
              Map.put(adjustment, "account_id", "not-a-uuid")
            ])
          ]
        }),
        nil,
        runtime_dependencies: dependencies(:create)
      )
    end
  end

  test "uses allocation identity in the write set rather than array position" do
    base =
      payload(%{
        "allocations" => [
          allocation("allocation-a", "60"),
          allocation("allocation-b", "40")
        ]
      })

    current =
      payload(%{
        "allocations" => [
          allocation("allocation-b", "35"),
          allocation("allocation-a", "60"),
          allocation("allocation-c", "5")
        ]
      })

    command =
      Payment.build!(current, base,
        runtime_dependencies: dependencies(:update),
        input_payload: current
      )

    assert Payment.write_set(command, base)["allocations"] == [
             %{
               "allocation_id" => "allocation-b",
               "operation" => "update",
               "paths" => [
                 %{
                   "operation" => "set",
                   "path" => "/allocations/allocation-b/amount"
                 }
               ]
             },
             %{
               "allocation_id" => "allocation-c",
               "operation" => "add",
               "paths" =>
                 Enum.map(
                   ~w(allocated_at amount document_amount document_currency final_allocation
                      historical_rate historical_rate_date historical_rate_metadata
                      historical_rate_source invoice_id operational_adjustments
                      original_document_amount original_functional_carrying_amount
                      previously_applied_document_amount previously_relieved_functional_amount
                      settlement_amount settlement_currency),
                   &%{
                     "operation" => "set",
                     "path" => "/allocations/allocation-c/#{&1}"
                   }
                 )
             }
           ]
  end

  test "records lifecycle operations truthfully" do
    base = payload()

    complete =
      Payment.build!(Map.put(base, "status", "completed"), base,
        semantic_action: :complete,
        runtime_dependencies: dependencies(:update, execution_surface: "not_hook_capable")
      )

    void =
      Payment.build!(Map.put(base, "status", "void"), base,
        semantic_action: :void,
        runtime_dependencies: dependencies(:update, execution_surface: "not_hook_capable")
      )

    delete =
      Payment.build!(Map.put(base, "status", "void"), base,
        semantic_action: :delete,
        runtime_dependencies: dependencies(:update, execution_surface: "not_hook_capable")
      )

    payout =
      Payment.build!(Map.put(base, "settlement_payout_id", "payout-1"), base,
        semantic_action: :link_to_payout,
        runtime_dependencies: dependencies(:update, execution_surface: "not_hook_capable")
      )

    assert complete["operation"] == "patch"
    assert complete["semantic_action"] == "complete"
    assert void["operation"] == "tombstone"
    assert void["semantic_action"] == "void"
    assert delete["operation"] == "tombstone"
    assert delete["semantic_action"] == "delete"
    assert payout["operation"] == "correct"
    assert payout["semantic_action"] == "link_to_payout"
  end

  test "binds dependency evidence reciprocally into the read set" do
    deps = dependencies(:create, accounts: [account_read(@account_id)])

    command =
      Payment.build!(
        payload(%{"deposit_to_account_id" => @account_id}),
        nil,
        runtime_dependencies: deps
      )

    locator = Payment.target_locator!(command["payload"])
    read_set = Payment.read_set(locator, nil, command)

    assert read_set["hook_execution"] == command["hook_execution"]
    assert read_set["entity_reads"] == command["entity_reads"]
    assert read_set["dependency_digest"] == command["dependency_digest"]
    assert HookExecutionEvidence.authenticates_stored?(command, read_set, 1)
  end

  test "binds and validates atomic application evidence in root command and read set" do
    authority_state = %{
      "action" => "create",
      "root_action" => "create",
      "target_locator" => Payment.target_locator!(payload()),
      "tenant_id" => @tenant_id
    }

    authority = %{
      "digest" => Digest.component("payment-application-authority", authority_state),
      "kind" => "payment_application_authority",
      "schema_version" => 1,
      "state" => authority_state
    }

    command =
      Payment.build!(payload(), nil,
        runtime_dependencies: dependencies(:create),
        atomic_companion_evidence: authority
      )

    {:ok, evidence} = Payment.application_evidence(authority, payload())
    read_set = Payment.read_set(Payment.target_locator!(payload()), nil, command)
    assert command["application_evidence"] == evidence
    assert read_set["application_evidence"] == evidence

    {:ok, effective_evidence} =
      Payment.application_evidence(authority, Map.put(payload(), "amount", "125"))

    assert effective_evidence["state"]["payment_amount"] == "125"
    refute effective_evidence["digest"] == evidence["digest"]

    tampered = put_in(command, ["application_evidence", "state", "payment_amount"], "101")

    assert {:unsupported, "payment_application_evidence_invalid"} =
             Payment.classify(tampered)

    assert_raise ArgumentError, "payment_application_evidence_invalid", fn ->
      Payment.build!(payload(), nil,
        runtime_dependencies: dependencies(:create),
        atomic_companion_evidence:
          put_in(authority, ["state", "target_locator", "source_id"], "forged")
      )
    end
  end

  test "dependency tamper and unsupported retained versions fail closed" do
    command =
      Payment.build!(payload(), nil, runtime_dependencies: dependencies(:create))

    tampered = put_in(command, ["entity_reads", "schema_version"], 2)

    assert {:unsupported, "payment_entity_reads_invalid"} = Payment.classify(tampered)

    tampered_digest = Map.put(command, "dependency_digest", String.duplicate("0", 64))

    assert {:unsupported, "payment_dependency_digest_invalid"} =
             Payment.classify(tampered_digest)

    assert_raise ArgumentError, ~r/not retained/, fn ->
      Payment.retry_command!(99, command, payload())
    end
  end

  test "locator identity excludes display and reference fields" do
    first =
      payload(%{
        "reference_number" => "CHECK-1",
        "deposit_to_account_code" => "1000"
      })

    second =
      payload(%{
        "reference_number" => "CHECK-2",
        "deposit_to_account_code" => "BANK"
      })

    assert Payment.target_locator!(first) == Payment.target_locator!(second)

    refute Payment.content_hash(%{document_type: Payment.id(), payload: first}) ==
             Payment.content_hash(%{document_type: Payment.id(), payload: second})
  end

  defp payload(overrides \\ %{}) do
    Map.merge(
      %{
        "source_id" => "payment-1",
        "source_system" => "test",
        "connection_id" => "30000000-0000-0000-0000-000000000001",
        "subsidiary_id" => nil,
        "amount" => "100",
        "currency" => "USD",
        "status" => "pending",
        "customer_id" => nil,
        "invoice_id" => nil,
        "payment_method" => "card",
        "payment_method_type" => "card",
        "payment_method_details" => %{},
        "reference_number" => nil,
        "memo" => nil,
        "deposit_to_account_id" => nil,
        "deposit_to_account_code" => nil,
        "fees" => nil,
        "balance_transaction_id" => nil,
        "fee_amount" => nil,
        "net_amount" => nil,
        "tax_amount" => nil,
        "fee_details" => [],
        "settlement_payout_id" => nil,
        "source_currency" => "USD",
        "settlement_currency" => "USD",
        "exchange_rate" => nil,
        "occurred_at" => "2026-07-26T00:00:00Z",
        "settled_at" => nil,
        "allocations" => [],
        "dimensions" => %{},
        "source_metadata" => %{},
        "metadata" => %{}
      },
      overrides
    )
  end

  defp allocation(id, amount) do
    %{
      "allocation_id" => id,
      "invoice_id" => "invoice-#{id}",
      "amount" => amount,
      "allocated_at" => nil,
      "document_amount" => nil,
      "document_currency" => nil,
      "settlement_amount" => nil,
      "settlement_currency" => nil,
      "original_document_amount" => nil,
      "original_functional_carrying_amount" => nil,
      "previously_applied_document_amount" => nil,
      "previously_relieved_functional_amount" => nil,
      "historical_rate" => nil,
      "historical_rate_date" => nil,
      "historical_rate_source" => nil,
      "historical_rate_metadata" => %{},
      "operational_adjustments" => [],
      "final_allocation" => false
    }
  end

  defp dependencies(action_type, opts \\ []) do
    selection = %{
      "action_type" => Atom.to_string(action_type),
      "entity_type" => "Payment",
      "event" => "before_save",
      "execution_surface" => Keyword.get(opts, :execution_surface, "before_save"),
      "hooks" => [],
      "schema_version" => 1
    }

    hook_execution = %{
      "executions" => [],
      "schema_version" => 1,
      "selection" => selection,
      "selection_digest" => Digest.component("hook-selection", selection)
    }

    entity_reads = %{
      "accounts" => Keyword.get(opts, :accounts, []),
      "customer" => Keyword.get(opts, :customer),
      "fx" => Keyword.get(opts, :fx),
      "invoices" => Keyword.get(opts, :invoices, []),
      "schema_version" => 1
    }

    %{
      "hook_execution" => hook_execution,
      "entity_reads" => entity_reads,
      "dependency_digest" =>
        Digest.component("payment-dependencies", %{
          "entity_reads" => entity_reads,
          "hook_execution" => hook_execution
        })
    }
  end

  defp operational_adjustment(account_id) do
    %{
      "type" => "fee",
      "account_id" => account_id,
      "side" => "debit",
      "transaction_amount" => "1",
      "transaction_currency" => "USD",
      "functional_amount" => "1",
      "exchange_rate" => "1",
      "exchange_rate_date" => "2026-07-26",
      "exchange_rate_source" => "accepted_input"
    }
  end

  defp account_read(id) do
    %{
      "connection_id" => nil,
      "entity" => "account",
      "id" => id,
      "reference" => nil,
      "source_id" => "cash-account",
      "source_system" => "manual",
      "tenant_id" => @tenant_id
    }
  end
end
