# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.BillPaymentTest do
  use ExUnit.Case, async: true

  alias Backfill.Provenance.Codecs.BillPayment
  alias Backfill.Provenance.{Digest, HookExecutionEvidence}

  @account_id "10000000-0000-0000-0000-000000000001"
  @vendor_id "20000000-0000-0000-0000-000000000001"
  @bill_id "30000000-0000-0000-0000-000000000001"
  @tenant_id "40000000-0000-0000-0000-000000000001"
  @connection_id "50000000-0000-0000-0000-000000000001"

  test "retains only authenticated create, update, and tombstone versions" do
    assert BillPayment.id() == "finance.bill_payment"
    assert BillPayment.retained_versions() == [1, 2, 3]
    assert BillPayment.replayable_versions() == [1, 2, 3]
    assert BillPayment.authenticated_versions() == [1, 2, 3]
    assert BillPayment.semantic_actions() == [:void, :delete]
  end

  test "normalizes dates, decimals, adjustments, and allocation order equivalently" do
    first =
      payload(%{
        "amount" => "100.00",
        "payment_date" => "2026-07-30",
        "allocations" => [
          allocation("allocation-b", @bill_id, "25.00"),
          allocation("allocation-a", @bill_id, Decimal.new("75"))
        ]
      })

    second =
      payload(%{
        "amount" => Decimal.new("100"),
        "payment_date" => ~D[2026-07-30],
        "allocations" => [
          allocation("allocation-a", @bill_id, "75.000"),
          allocation("allocation-b", @bill_id, Decimal.new("25"))
        ]
      })

    normalized = BillPayment.normalize_payload(first)

    assert Enum.map(normalized["allocations"], & &1["allocation_id"]) == [
             "allocation-a",
             "allocation-b"
           ]

    assert BillPayment.content_hash(%{document_type: BillPayment.id(), payload: first}) ==
             BillPayment.content_hash(%{document_type: BillPayment.id(), payload: second})
  end

  test "requires stable unique allocation identity and consistent VendorBill references" do
    deps = dependencies(:create)

    payment_payload =
      payload(%{
        "bill_id" => nil,
        "allocations" => [
          allocation("allocation-a", @bill_id, "75"),
          allocation("allocation-b", Ecto.UUID.generate(), "25")
        ]
      })

    command =
      BillPayment.build!(
        payment_payload,
        nil,
        runtime_dependencies: deps,
        atomic_companion_evidence: authority(:create, :create, payment_payload)
      )

    retry =
      BillPayment.retry_command!(
        command["codec_version"],
        command,
        payload(%{
          "bill_id" => nil,
          "allocations" => Enum.reverse(command["input_payload"]["allocations"])
        })
      )

    assert retry["input_payload"] == command["input_payload"]

    assert_raise ArgumentError, "bill_payment_allocation_id_required", fn ->
      BillPayment.build!(
        payload(%{
          "allocations" => [
            allocation(nil, @bill_id, "100") |> Map.delete("allocation_id")
          ]
        }),
        nil,
        runtime_dependencies: deps
      )
    end

    assert_raise ArgumentError, "bill_payment_allocation_id_duplicate", fn ->
      BillPayment.build!(
        payload(%{
          "allocations" => [
            allocation("duplicate", @bill_id, "50"),
            allocation("duplicate", @bill_id, "50")
          ]
        }),
        nil,
        runtime_dependencies: deps
      )
    end

    assert_raise ArgumentError, "bill_payment_allocation_bill_reference_conflict", fn ->
      BillPayment.build!(
        payload(%{
          "bill_id" => @bill_id,
          "allocations" => [
            allocation("allocation-a", Ecto.UUID.generate(), "100")
          ]
        }),
        nil,
        runtime_dependencies: deps
      )
    end
  end

  test "uses only UUID account_id authority for operational adjustments" do
    adjustment = operational_adjustment(@account_id)

    command =
      BillPayment.build!(
        payload(%{
          "allocations" => [
            allocation("allocation-a", @bill_id, "100")
            |> Map.put("operational_adjustments", [adjustment])
          ]
        }),
        nil,
        runtime_dependencies: dependencies(:create, accounts: [account_read(@account_id)]),
        atomic_companion_evidence: authority(:create, :create, payload())
      )

    assert {:conflict_required, "bill_payment_dependency_verification_required"} =
             BillPayment.classify(command)

    assert_raise ArgumentError, "bill_payment_adjustment_account_id_required", fn ->
      BillPayment.build!(
        payload(%{
          "allocations" => [
            allocation("allocation-a", @bill_id, "100")
            |> Map.put("operational_adjustments", [
              Map.put(adjustment, "account_id", nil)
            ])
          ]
        }),
        nil,
        runtime_dependencies: dependencies(:create)
      )
    end

    assert_raise ArgumentError, "bill_payment_adjustment_schema_unsupported", fn ->
      BillPayment.build!(
        payload(%{
          "allocations" => [
            allocation("allocation-a", @bill_id, "100")
            |> Map.put("operational_adjustments", [
              adjustment |> Map.delete("account_id") |> Map.put("account_code", "1000")
            ])
          ]
        }),
        nil,
        runtime_dependencies: dependencies(:create)
      )
    end

    assert_raise ArgumentError, "bill_payment_adjustment_account_id_invalid", fn ->
      BillPayment.build!(
        payload(%{
          "allocations" => [
            allocation("allocation-a", @bill_id, "100")
            |> Map.put("operational_adjustments", [
              Map.put(adjustment, "account_id", "not-a-uuid")
            ])
          ]
        }),
        nil,
        runtime_dependencies: dependencies(:create)
      )
    end
  end

  test "preserves the exact UUID payment account as authenticated header authority" do
    payment_payload = payload(%{"payment_account_id" => @account_id})

    command =
      BillPayment.build!(payment_payload, nil,
        runtime_dependencies: dependencies(:create, accounts: [account_read(@account_id)]),
        atomic_companion_evidence: authority(:create, :create, payment_payload)
      )

    assert command["payload"]["payment_account_id"] == @account_id
    assert get_in(command, ["entity_reads", "accounts"]) == [account_read(@account_id)]

    assert_raise ArgumentError, "bill_payment_account_id_invalid", fn ->
      invalid = payload(%{"payment_account_id" => "not-a-uuid"})

      BillPayment.build!(invalid, nil,
        runtime_dependencies: dependencies(:create),
        atomic_companion_evidence: authority(:create, :create, invalid)
      )
    end
  end

  test "binds lifecycle and application authority reciprocally" do
    authority_state = %{
      "action" => "create",
      "root_action" => "create",
      "target_locator" => BillPayment.target_locator!(payload()),
      "tenant_id" => @tenant_id
    }

    authority = %{
      "digest" => Digest.component("bill-payment-application-authority", authority_state),
      "kind" => "bill_payment_application_authority",
      "schema_version" => 1,
      "state" => authority_state
    }

    command =
      BillPayment.build!(payload(), nil,
        runtime_dependencies: dependencies(:create),
        atomic_companion_evidence: authority
      )

    {:ok, evidence} = BillPayment.application_evidence(authority, payload())
    read_set = BillPayment.read_set(BillPayment.target_locator!(payload()), nil, command)

    assert command["application_evidence"] == evidence
    assert read_set["application_evidence"] == evidence
    assert command["entity_reads"] == read_set["entity_reads"]
    assert HookExecutionEvidence.authenticates_stored?(command, read_set, 1)

    delete =
      BillPayment.build!(
        payload(%{"status" => "void", "approval_status" => "void"}),
        payload(),
        semantic_action: :delete,
        runtime_dependencies: dependencies(:update, execution_surface: "not_hook_capable"),
        atomic_companion_evidence:
          authority(:delete, :update, payload(%{"status" => "void", "approval_status" => "void"}))
      )

    assert delete["operation"] == "tombstone"
    assert delete["semantic_action"] == "delete"

    tampered = put_in(command, ["application_evidence", "state", "bill_payment_amount"], "101")

    assert {:unsupported, "bill_payment_application_evidence_invalid"} =
             BillPayment.classify(tampered)

    assert_raise ArgumentError, "bill_payment_application_evidence_required", fn ->
      BillPayment.build!(payload(), nil, runtime_dependencies: dependencies(:create))
    end
  end

  test "write sets address allocations by allocation_id and dependency tamper fails closed" do
    base =
      payload(%{
        "allocations" => [
          allocation("allocation-a", @bill_id, "60"),
          allocation("allocation-b", @bill_id, "40")
        ]
      })

    current =
      payload(%{
        "allocations" => [
          allocation("allocation-b", @bill_id, "35"),
          allocation("allocation-a", @bill_id, "65")
        ]
      })

    command =
      BillPayment.build!(current, base,
        runtime_dependencies: dependencies(:update),
        atomic_companion_evidence: authority(:update, :update, current)
      )

    assert Enum.map(BillPayment.write_set(command, base)["allocations"], & &1["allocation_id"]) ==
             ["allocation-a", "allocation-b"]

    tampered = put_in(command, ["entity_reads", "schema_version"], 2)

    assert {:unsupported, "bill_payment_entity_reads_invalid"} =
             BillPayment.classify(tampered)

    assert_raise ArgumentError, ~r/not retained/, fn ->
      BillPayment.retry_command!(99, command, current)
    end
  end

  defp payload(overrides \\ %{}) do
    Map.merge(
      %{
        "source_id" => "bill-payment-1",
        "source_system" => "api",
        "connection_id" => @connection_id,
        "subsidiary_id" => nil,
        "vendor_id" => @vendor_id,
        "bill_id" => @bill_id,
        "payment_number" => "CHECK-1",
        "amount" => "100",
        "currency" => "USD",
        "payment_date" => "2026-07-30",
        "payment_method" => "check",
        "payment_method_type" => "check",
        "payment_method_details" => %{},
        "memo" => nil,
        "status" => "completed",
        "approval_status" => "approved",
        "is_1099_eligible" => false,
        "form_1099_type" => nil,
        "allocations" => [allocation("allocation-a", @bill_id, "100")],
        "metadata" => %{}
      },
      overrides
    )
  end

  defp allocation(id, bill_id, amount) do
    %{
      "allocation_id" => id,
      "bill_id" => bill_id,
      "amount" => amount,
      "allocated_on" => "2026-07-30",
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
      "entity_type" => "BillPayment",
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
      "vendor" => vendor_read(),
      "vendor_bills" => [vendor_bill_read()],
      "fx" => nil,
      "schema_version" => 1
    }

    %{
      "hook_execution" => hook_execution,
      "entity_reads" => entity_reads,
      "dependency_digest" =>
        Digest.component("bill-payment-dependencies", %{
          "entity_reads" => entity_reads,
          "hook_execution" => hook_execution
        })
    }
  end

  defp authority(action, root_action, payload) do
    state = %{
      "action" => Atom.to_string(action),
      "root_action" => Atom.to_string(root_action),
      "target_locator" => BillPayment.target_locator!(payload),
      "tenant_id" => @tenant_id
    }

    %{
      "digest" => Digest.component("bill-payment-application-authority", state),
      "kind" => "bill_payment_application_authority",
      "schema_version" => 1,
      "state" => state
    }
  end

  defp vendor_read do
    %{
      "connection_id" => nil,
      "entity" => "vendor",
      "id" => @vendor_id,
      "reference" => @vendor_id,
      "source_id" => "vendor-1",
      "source_system" => "manual",
      "tenant_id" => @tenant_id
    }
  end

  defp vendor_bill_read do
    %{
      "connection_id" => nil,
      "content_hash" => String.duplicate("a", 64),
      "document_type" => "finance.vendor_bill",
      "entity" => "vendor_bill",
      "id" => @bill_id,
      "reference" => @bill_id,
      "source_id" => "bill-1",
      "source_system" => "manual",
      "tenant_id" => @tenant_id,
      "version_id" => "60000000-0000-0000-0000-000000000001"
    }
  end

  defp account_read(id) do
    %{
      "connection_id" => nil,
      "entity" => "account",
      "id" => id,
      "reference" => nil,
      "source_id" => "expense-account",
      "source_system" => "manual",
      "tenant_id" => @tenant_id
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
      "exchange_rate_date" => "2026-07-30",
      "exchange_rate_source" => "accepted_input",
      "exchange_rate_metadata" => %{}
    }
  end
end
