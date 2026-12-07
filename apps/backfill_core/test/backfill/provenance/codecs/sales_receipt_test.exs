# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.SalesReceiptTest do
  use ExUnit.Case, async: true

  alias Backfill.Provenance.Codecs.SalesReceipt
  alias Backfill.Provenance.{Digest, HookExecutionEvidence}

  @account_id "10000000-0000-0000-0000-000000000001"
  @other_account_id "10000000-0000-0000-0000-000000000002"
  @tenant_id "20000000-0000-0000-0000-000000000001"

  test "retains authenticated create, update, lifecycle, and tombstone versions only" do
    assert SalesReceipt.id() == "finance.sales_receipt"
    assert SalesReceipt.retained_versions() == [1, 2, 3, 4]
    assert SalesReceipt.replayable_versions() == [1, 2, 3, 4]
    assert SalesReceipt.authenticated_versions() == [1, 2, 3, 4]
    assert SalesReceipt.semantic_actions() == [:submit, :approve, :reject, :void, :delete]

    assert_raise ArgumentError, "sales_receipt_physical_destroy_forbidden", fn ->
      SalesReceipt.version(:destroy, dependencies(:update))
    end
  end

  test "normalizes numeric, temporal, UUID-case, metadata, and line-order equivalents" do
    first =
      payload(%{
        "total_amount" => 100.0,
        "approved_at" => ~N[2026-07-26 01:02:03.000000],
        "revenue_account_id" => String.upcase(@account_id),
        "metadata" => %{"business_class" => "operating", "empty" => %{}},
        "lines" => [line("line-b", 40), line("line-a", 60)]
      })

    second =
      payload(%{
        "total_amount" => Decimal.new("100"),
        "approved_at" => ~U[2026-07-26 01:02:03.000000Z],
        "revenue_account_id" => @account_id,
        "metadata" => %{"empty" => %{}, "business_class" => "operating"},
        "lines" => [line("line-a", "60"), line("line-b", "40")]
      })

    normalized = SalesReceipt.normalize_payload(first)
    assert Enum.map(normalized["lines"], & &1["line_key"]) == ["line-a", "line-b"]
    assert normalized["total_amount"] == "100"
    assert normalized["approved_at"] == "2026-07-26T01:02:03.000000Z"
    assert normalized["revenue_account_id"] == @account_id

    assert SalesReceipt.content_hash(%{document_type: SalesReceipt.id(), payload: first}) ==
             SalesReceipt.content_hash(%{document_type: SalesReceipt.id(), payload: second})
  end

  test "requires stable non-positional line identity and UUID account authority" do
    promoted =
      payload(%{
        "lines" => [
          line("line_1", "100")
          |> Map.put("line_ref", "provider-line-7")
        ]
      })

    command =
      SalesReceipt.build!(promoted, nil,
        runtime_dependencies: dependencies(:create, accounts: [account_read(@account_id)])
      )

    assert get_in(command, ["payload", "lines", Access.at(0), "line_key"]) ==
             "provider-line-7"

    for {bad_payload, reason} <- [
          {payload(%{"lines" => [line(nil, "100")]}), "sales_receipt_line_key_missing"},
          {payload(%{"lines" => [line("line_7", "100")]}), "sales_receipt_line_key_unstable"},
          {payload(%{"lines" => [line("line-a", "100") |> Map.put("account_id", "bad")]}),
           "sales_receipt_account_id_invalid"},
          {payload(%{
             "revenue_account_id" => nil,
             "revenue_account_code" => "4000"
           }), "sales_receipt_account_id_required"}
        ] do
      assert_raise ArgumentError, reason, fn ->
        SalesReceipt.build!(bad_payload, nil, runtime_dependencies: dependencies(:create))
      end
    end

    assert_raise ArgumentError, "sales_receipt_line_key_duplicate", fn ->
      SalesReceipt.build!(
        payload(%{"lines" => [line("same", "60"), line("same", "40")]}),
        nil,
        runtime_dependencies: dependencies(:create)
      )
    end
  end

  test "write evidence is stable across reorder and explicit for insert, update, and delete" do
    base =
      payload(%{
        "lines" => [
          line("line-a", "60") |> Map.put("line_number", 1),
          line("line-b", "40") |> Map.put("line_number", 2)
        ]
      })

    reordered = Map.put(base, "lines", Enum.reverse(base["lines"]))

    assert reordered
           |> SalesReceipt.build!(base, runtime_dependencies: dependencies(:update))
           |> SalesReceipt.write_set(base)
           |> Map.fetch!("lines") == []

    current =
      payload(%{
        "lines" => [
          line("line-a", "55") |> Map.put("line_number", 1),
          line("line-c", "45") |> Map.put("line_number", 3)
        ]
      })

    command =
      SalesReceipt.build!(current, base,
        runtime_dependencies: dependencies(:update),
        input_payload: current
      )

    assert Enum.map(SalesReceipt.write_set(command, base)["lines"], fn change ->
             {change["line_key"], change["operation"]}
           end) == [{"line-a", "update"}, {"line-b", "remove"}, {"line-c", "add"}]
  end

  test "binds hook, entity, and unlinked-bank evidence reciprocally and rejects tampering" do
    deps = dependencies(:create, accounts: [account_read(@account_id)])
    command = SalesReceipt.build!(payload(), nil, runtime_dependencies: deps)
    read_set = SalesReceipt.read_set(SalesReceipt.target_locator!(payload()), nil, command)

    assert command["hook_execution"] == read_set["hook_execution"]
    assert command["entity_reads"] == read_set["entity_reads"]
    assert command["bank_linkage"] == read_set["bank_linkage"]
    assert command["dependency_digest"] == read_set["dependency_digest"]
    assert HookExecutionEvidence.authenticates_stored?(command, read_set, 1)

    forged =
      put_in(command, ["bank_linkage", "bank_transaction_id"], Ecto.UUID.generate())

    assert {:unsupported, "sales_receipt_dependency_evidence_invalid"} =
             SalesReceipt.classify(forged)

    forged = Map.put(command, "dependency_digest", String.duplicate("0", 64))

    assert {:unsupported, "sales_receipt_dependency_evidence_invalid"} =
             SalesReceipt.classify(forged)
  end

  test "records lifecycle, void, and semantic tombstone operations" do
    base = payload()
    deps = dependencies(:update, execution_surface: "not_hook_capable")

    for {action, version, operation} <- [
          {:submit, 3, "replace"},
          {:approve, 3, "replace"},
          {:reject, 3, "replace"},
          {:void, 4, "void"},
          {:delete, 4, "tombstone"}
        ] do
      command =
        SalesReceipt.build!(base, base,
          semantic_action: action,
          runtime_dependencies: deps
        )

      assert command["codec_version"] == version
      assert command["operation"] == operation
      assert command["semantic_action"] == Atom.to_string(action)
    end
  end

  defp payload(overrides \\ %{}) do
    Map.merge(
      %{
        "id" => nil,
        "source_id" => "sales-receipt-1",
        "source_system" => "test",
        "connection_id" => "30000000-0000-0000-0000-000000000001",
        "subsidiary_id" => nil,
        "receipt_number" => "SR-1",
        "document_number" => "SR-1",
        "status" => "draft",
        "approval_status" => "draft",
        "submitted_at" => nil,
        "approved_at" => nil,
        "approved_by" => nil,
        "memo" => nil,
        "category" => "services",
        "currency" => "USD",
        "amount" => "100",
        "total_amount" => "100",
        "subtotal" => "100",
        "tax_amount" => "0",
        "discount_amount" => "0",
        "payment_method" => nil,
        "document_date" => "2026-07-26",
        "effective_date" => "2026-07-26",
        "receipt_date" => "2026-07-26",
        "sales_rep_id" => nil,
        "ship_method" => nil,
        "customer_id" => nil,
        "customer_name" => nil,
        "revenue_account_id" => @account_id,
        "revenue_account_code" => nil,
        "deposit_to_account_id" => @other_account_id,
        "deposit_to_account_code" => nil,
        "bank_transaction_id" => nil,
        "location_id" => nil,
        "register_id" => nil,
        "billing_address" => %{},
        "shipping_address" => %{},
        "billing_state" => nil,
        "billing_country_code" => nil,
        "lines" => [line("line-a", "100")],
        "dimensions" => %{},
        "metadata" => %{}
      },
      overrides
    )
  end

  defp line(key, amount) do
    %{
      "line_number" => 1,
      "line_key" => key,
      "line_ref" => nil,
      "line_type" => "product",
      "detail" => %{},
      "description" => "Sale",
      "amount" => amount,
      "currency" => "USD",
      "quantity" => "1",
      "unit_amount" => amount,
      "sku" => nil,
      "product_id" => nil,
      "class_id" => nil,
      "location_id" => nil,
      "account_id" => @account_id,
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
      "dimensions" => %{},
      "metadata" => %{}
    }
  end

  defp dependencies(action_type, opts \\ []) do
    selection = %{
      "action_type" => Atom.to_string(action_type),
      "entity_type" => "SalesReceipt",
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
      "customer" => nil,
      "schema_version" => 1
    }

    bank_linkage = %{
      "authority" => "ordinary_unlinked_only",
      "bank_transaction_id" => nil,
      "schema_version" => 1
    }

    dependencies = %{
      "bank_linkage" => bank_linkage,
      "entity_reads" => entity_reads,
      "hook_execution" => hook_execution
    }

    Map.put(
      dependencies,
      "dependency_digest",
      Digest.component("sales-receipt-dependencies", dependencies)
    )
  end

  defp account_read(id) do
    %{
      "connection_id" => nil,
      "entity" => "account",
      "id" => id,
      "reference" => nil,
      "source_id" => "sales",
      "source_system" => "manual",
      "tenant_id" => @tenant_id
    }
  end
end
