# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.RefundReceiptTest do
  use ExUnit.Case, async: true

  alias Backfill.Provenance.Codecs.RefundReceipt
  alias Backfill.Provenance.{Digest, HookExecutionEvidence, RefundReceiptCommandIdentity}

  @account_id "10000000-0000-0000-0000-000000000001"
  @second_account_id "10000000-0000-0000-0000-000000000002"
  @tenant_id "20000000-0000-0000-0000-000000000001"
  @source_receipt_id "40000000-0000-0000-0000-000000000001"

  test "derives retry-stable source identity from server surface and command identity" do
    first = RefundReceiptCommandIdentity.generated_source_id(:api, "command-1")

    assert first == RefundReceiptCommandIdentity.generated_source_id(:api, "command-1")
    refute first == RefundReceiptCommandIdentity.generated_source_id(:api, "command-2")
    refute first == RefundReceiptCommandIdentity.generated_source_id(:mcp, "command-1")
    assert String.starts_with?(first, "api-")
  end

  test "retains authenticated create, update, lifecycle, and tombstone versions" do
    assert RefundReceipt.id() == "finance.refund_receipt"
    assert RefundReceipt.retained_versions() == [1, 2, 3, 4]
    assert RefundReceipt.replayable_versions() == [1, 2, 3, 4]
    assert RefundReceipt.authenticated_versions() == [1, 2, 3, 4]
    assert RefundReceipt.semantic_actions() == [:complete, :void, :delete]

    assert_raise ArgumentError, "refund_receipt_physical_destroy_forbidden", fn ->
      RefundReceipt.version(:destroy, dependencies(:update))
    end
  end

  test "normalizes numeric, temporal, UUID, metadata, and line-order equivalents" do
    first =
      payload(%{
        "total_amount" => 100.0,
        "refund_date" => ~N[2026-07-28 01:02:03.000000],
        "metadata" => %{"business_reference" => "return-1", "empty" => %{}},
        "lines" => [
          line("line-b", 40.0, @second_account_id),
          line("line-a", 60, String.upcase(@account_id))
        ]
      })

    second =
      payload(%{
        "total_amount" => Decimal.new("100"),
        "refund_date" => ~U[2026-07-28 01:02:03.000000Z],
        "metadata" => %{"empty" => %{}, "business_reference" => "return-1"},
        "lines" => [
          line("line-a", "60", @account_id),
          line("line-b", Decimal.new("40"), @second_account_id)
        ]
      })

    normalized = RefundReceipt.normalize_payload(first)
    assert Enum.map(normalized["lines"], & &1["line_key"]) == ["line-a", "line-b"]
    assert normalized["refund_date"] == "2026-07-28T01:02:03.000000Z"

    assert get_in(normalized, ["lines", Access.at(0), "account_id"]) ==
             @account_id

    assert RefundReceipt.content_hash(%{document_type: RefundReceipt.id(), payload: first}) ==
             RefundReceipt.content_hash(%{
               document_type: RefundReceipt.id(),
               payload: second
             })
  end

  test "promotes provider refs and rejects missing, positional, duplicate, and code-only lines" do
    promoted =
      line("line_1", "100", @account_id)
      |> Map.put("line_ref", "provider-line-7")

    command =
      RefundReceipt.build!(payload(%{"lines" => [promoted]}), nil,
        runtime_dependencies: dependencies(:create, [@account_id])
      )

    assert get_in(command, ["payload", "lines", Access.at(0), "line_key"]) ==
             "provider-line-7"

    for {bad_line, reason} <- [
          {line(nil, "100", @account_id), "refund_receipt_line_key_missing"},
          {line("line_7", "100", @account_id), "refund_receipt_line_key_unstable"},
          {line("line-a", "100", "not-a-uuid"), "refund_receipt_line_account_id_invalid"},
          {line("line-a", "100", nil) |> Map.put("account_code", "4000"),
           "refund_receipt_line_account_id_required"}
        ] do
      assert_raise ArgumentError, reason, fn ->
        RefundReceipt.build!(payload(%{"lines" => [bad_line]}), nil,
          runtime_dependencies: dependencies(:create)
        )
      end
    end

    assert_raise ArgumentError, "refund_receipt_line_key_duplicate", fn ->
      RefundReceipt.build!(
        payload(%{
          "lines" => [
            line("same", "60", @account_id),
            line("same", "40", @account_id)
          ]
        }),
        nil,
        runtime_dependencies: dependencies(:create, [@account_id])
      )
    end
  end

  test "requires deposit and line account UUID authority instead of display codes" do
    for {overrides, reason} <- [
          {%{"deposit_to_account_id" => "not-a-uuid"},
           "refund_receipt_deposit_account_id_invalid"},
          {%{
             "deposit_to_account_id" => nil,
             "lines" => [
               line("line-a", "100", nil) |> Map.put("account_code", "1000")
             ]
           }, "refund_receipt_line_account_id_required"}
        ] do
      assert_raise ArgumentError, reason, fn ->
        RefundReceipt.build!(payload(overrides), nil, runtime_dependencies: dependencies(:create))
      end
    end
  end

  test "uses stable line identity for reorder, insertion, correction, and removal" do
    base =
      payload(%{
        "lines" => [
          line("line-a", "60", @account_id) |> Map.put("line_number", 1),
          line("line-b", "40", @second_account_id) |> Map.put("line_number", 2)
        ]
      })

    reordered = Map.put(base, "lines", Enum.reverse(base["lines"]))

    assert reordered
           |> RefundReceipt.build!(base,
             runtime_dependencies: dependencies(:update, [@account_id, @second_account_id])
           )
           |> RefundReceipt.write_set(base)
           |> Map.fetch!("lines") == []

    current =
      payload(%{
        "lines" => [
          line("line-a", "55", @account_id),
          line("line-c", "45", @second_account_id)
        ]
      })

    command =
      RefundReceipt.build!(current, base,
        runtime_dependencies: dependencies(:update, [@account_id, @second_account_id])
      )

    assert Enum.map(RefundReceipt.write_set(command, base)["lines"], fn change ->
             {change["line_key"], change["operation"]}
           end) == [{"line-a", "update"}, {"line-b", "remove"}, {"line-c", "add"}]
  end

  test "records complete, void, and delete semantics without physical destruction" do
    base = payload()
    deps = dependencies(:update, [@account_id], "not_hook_capable")

    for {action, version, operation} <- [
          {:complete, 3, "replace"},
          {:void, 4, "void"},
          {:delete, 4, "tombstone"}
        ] do
      command =
        RefundReceipt.build!(base, base,
          semantic_action: action,
          runtime_dependencies: deps
        )

      assert command["codec_version"] == version
      assert command["operation"] == operation
      assert command["semantic_action"] == Atom.to_string(action)

      assert get_in(command, ["hook_execution", "selection", "execution_surface"]) ==
               "not_hook_capable"
    end
  end

  test "binds authenticated hook and entity reads reciprocally and rejects tampering" do
    deps = dependencies(:create, [@account_id])
    command = RefundReceipt.build!(payload(), nil, runtime_dependencies: deps)
    read_set = RefundReceipt.read_set(RefundReceipt.target_locator!(payload()), nil, command)

    assert command["hook_execution"] == read_set["hook_execution"]
    assert command["entity_reads"] == read_set["entity_reads"]
    assert command["dependency_digest"] == read_set["dependency_digest"]
    assert HookExecutionEvidence.authenticates_stored?(command, read_set, 1)

    tampered = Map.put(command, "dependency_digest", String.duplicate("0", 64))

    assert {:unsupported, "refund_receipt_dependency_evidence_invalid"} =
             RefundReceipt.classify(tampered)
  end

  test "binds an authenticated SalesReceipt causal companion to the root command" do
    linked_payload =
      payload(%{
        "source_metadata" => %{
          "origin_document_id" => @source_receipt_id,
          "origin_document_type" => "sales_receipt"
        }
      })

    state = %{
      "source_document_id" => @source_receipt_id,
      "source_document_type" => "sales_receipt",
      "target_locator" => RefundReceipt.target_locator!(linked_payload),
      "tenant_id" => @tenant_id
    }

    evidence = %{
      "digest" => Digest.component("refund-receipt-source-link-authority", state),
      "kind" => "refund_receipt_source_link_authority",
      "schema_version" => 1,
      "state" => state
    }

    command =
      RefundReceipt.build!(linked_payload, nil,
        runtime_dependencies: dependencies(:create, [@account_id]),
        atomic_companion_evidence: evidence
      )

    assert command["source_link_evidence"] == evidence

    tampered =
      put_in(
        command,
        ["source_link_evidence", "state", "source_document_id"],
        Ecto.UUID.generate()
      )

    assert {:conflict_required, "refund_receipt_source_link_evidence_invalid"} =
             RefundReceipt.classify(tampered)

    assert {:conflict_required, "refund_receipt_source_link_evidence_invalid"} =
             command
             |> Map.put("source_link_evidence", "not-authenticated-evidence")
             |> RefundReceipt.classify()
  end

  defp payload(overrides \\ %{}) do
    Map.merge(
      %{
        "id" => nil,
        "source_id" => "refund-1",
        "source_system" => "test",
        "connection_id" => "30000000-0000-0000-0000-000000000001",
        "subsidiary_id" => nil,
        "document_number" => "RR-1",
        "status" => "pending",
        "reason" => "requested_by_customer",
        "memo" => nil,
        "refund_method" => nil,
        "currency" => "USD",
        "total_amount" => "100",
        "subtotal" => "100",
        "tax_amount" => "0",
        "discount_amount" => "0",
        "document_date" => "2026-07-28",
        "effective_date" => "2026-07-28",
        "refund_date" => "2026-07-28T00:00:00.000000Z",
        "customer_id" => nil,
        "payment_id" => nil,
        "original_payment_currency" => nil,
        "charge_id" => nil,
        "deposit_to_account_id" => @account_id,
        "credit_memo_id" => nil,
        "balance_transaction_id" => nil,
        "fee_amount" => nil,
        "net_amount" => nil,
        "fee_details" => [],
        "source_currency" => nil,
        "settlement_currency" => nil,
        "exchange_rate" => nil,
        "source_metadata" => %{},
        "billing_address" => %{},
        "shipping_address" => %{},
        "billing_state" => nil,
        "billing_country_code" => nil,
        "lines" => [line("line-a", "100", @account_id)],
        "dimensions" => %{},
        "metadata" => %{}
      },
      overrides
    )
  end

  defp line(key, amount, account_id) do
    %{
      "line_number" => 1,
      "line_key" => key,
      "line_ref" => nil,
      "line_type" => "product",
      "detail" => %{},
      "description" => "Returned item",
      "amount" => amount,
      "currency" => "USD",
      "quantity" => "1",
      "unit_amount" => amount,
      "sku" => nil,
      "product_id" => nil,
      "class_id" => nil,
      "location_id" => nil,
      "account_id" => account_id,
      "account_code" => nil,
      "tax_code" => nil,
      "tax_amount" => "0",
      "taxable_amount" => amount,
      "tax_rate" => "0",
      "tax_status" => nil,
      "tax_exempt_reason" => nil,
      "discount_amount" => "0",
      "amount_includes_tax" => false,
      "tax_details" => [],
      "product" => %{},
      "payment_line_ref" => nil,
      "charge_line_ref" => nil,
      "dimensions" => %{},
      "metadata" => %{}
    }
  end

  defp dependencies(action_type, account_ids \\ [], execution_surface \\ "before_save") do
    selection = %{
      "action_type" => Atom.to_string(action_type),
      "entity_type" => "RefundReceipt",
      "event" => "before_save",
      "execution_surface" => execution_surface,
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
      "accounts" => Enum.map(account_ids, &account_read/1),
      "customer" => nil,
      "schema_version" => 1
    }

    dependencies = %{
      "entity_reads" => entity_reads,
      "hook_execution" => hook_execution
    }

    Map.put(
      dependencies,
      "dependency_digest",
      Digest.component("refund-receipt-dependencies", dependencies)
    )
  end

  defp account_read(id) do
    %{
      "connection_id" => nil,
      "entity" => "account",
      "id" => id,
      "reference" => nil,
      "reference_domain" => nil,
      "source_id" => "account-#{id}",
      "source_system" => "manual",
      "tenant_id" => @tenant_id
    }
  end
end
