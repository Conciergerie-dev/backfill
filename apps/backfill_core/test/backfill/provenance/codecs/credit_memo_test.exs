# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.CreditMemoTest do
  use ExUnit.Case, async: true

  alias Backfill.Provenance.Codecs.CreditMemo
  alias Backfill.Provenance.{Digest, HookExecutionEvidence}

  @account_id "10000000-0000-0000-0000-000000000001"
  @caseful_account_id "abcdef00-0000-0000-0000-00000000abcd"
  @tenant_id "20000000-0000-0000-0000-000000000001"
  @customer_id "30000000-0000-0000-0000-000000000001"

  test "retains only authenticated replayable command versions" do
    assert CreditMemo.id() == "finance.credit_memo"
    assert CreditMemo.retained_versions() == [1, 2, 3, 4, 5, 6]
    assert CreditMemo.replayable_versions() == [1, 2, 3, 4, 5, 6]
    assert CreditMemo.authenticated_versions() == [1, 2, 3, 4, 5, 6]

    assert CreditMemo.semantic_actions() == [
             :submit,
             :approve,
             :reject,
             :void,
             :delete,
             :update_application_balance
           ]

    assert_raise ArgumentError, "credit_memo_physical_destroy_forbidden", fn ->
      CreditMemo.version(:destroy, dependencies(:update))
    end

    assert_raise ArgumentError, ~r/not retained/, fn ->
      CreditMemo.retry_command!(99, %{}, payload())
    end
  end

  test "normalizes numeric, temporal, empty-map, metadata, and line-order equivalents" do
    first =
      payload(%{
        "total_amount" => 100.0,
        "amount_applied" => 25,
        "amount_remaining" => "75.000",
        "approved_at" => ~N[2026-07-26 01:02:03.000000],
        "metadata" => %{"business_class" => "operating", "empty" => %{}},
        "lines" => [
          line("line-b", 40.0),
          line("line-a", 60)
          |> Map.put("account_id", String.upcase(@caseful_account_id))
        ]
      })

    second =
      payload(%{
        "total_amount" => Decimal.new("100"),
        "amount_applied" => "25",
        "amount_remaining" => Decimal.new("75"),
        "approved_at" => ~U[2026-07-26 01:02:03.000000Z],
        "metadata" => %{"empty" => %{}, "business_class" => "operating"},
        "lines" => [
          line("line-a", "60") |> Map.put("account_id", @caseful_account_id),
          line("line-b", Decimal.new("40"))
        ]
      })

    normalized = CreditMemo.normalize_payload(first)
    assert Enum.map(normalized["lines"], & &1["line_key"]) == ["line-a", "line-b"]
    assert normalized["amount_applied"] == "25"
    assert normalized["approved_at"] == "2026-07-26T01:02:03.000000Z"

    assert get_in(normalized, ["lines", Access.at(0), "account_id"]) ==
             @caseful_account_id

    assert CreditMemo.content_hash(%{document_type: CreditMemo.id(), payload: first}) ==
             CreditMemo.content_hash(%{document_type: CreditMemo.id(), payload: second})

    changed_business_metadata =
      put_in(second, ["metadata", "business_class"], "financing")

    refute CreditMemo.content_hash(%{document_type: CreditMemo.id(), payload: first}) ==
             CreditMemo.content_hash(%{
               document_type: CreditMemo.id(),
               payload: changed_business_metadata
             })
  end

  test "strips only the documented provenance envelope" do
    first =
      payload(%{
        "metadata" => %{
          "backfill" => %{"provenance" => %{"provider_event_id" => "event-a"}},
          "business_reference" => "return-1"
        }
      })

    second =
      payload(%{
        "metadata" => %{
          "backfill" => %{"provenance" => %{"provider_event_id" => "event-b"}},
          "business_reference" => "return-1"
        }
      })

    assert CreditMemo.content_hash(%{document_type: CreditMemo.id(), payload: first}) ==
             CreditMemo.content_hash(%{document_type: CreditMemo.id(), payload: second})

    refute CreditMemo.content_hash(%{document_type: CreditMemo.id(), payload: first}) ==
             CreditMemo.content_hash(%{
               document_type: CreditMemo.id(),
               payload: put_in(second, ["metadata", "business_reference"], "return-2")
             })
  end

  test "promotes provider line refs and rejects missing, duplicate, UI, and account-code identity" do
    promoted =
      payload(%{
        "lines" => [
          line("line_1", "100")
          |> Map.put("line_ref", "provider-line-7")
          |> Map.put("account_code", nil)
        ]
      })

    command =
      CreditMemo.build!(promoted, nil,
        runtime_dependencies: dependencies(:create, accounts: [account_read(@account_id)])
      )

    assert get_in(command, ["payload", "lines", Access.at(0), "line_key"]) ==
             "provider-line-7"

    for {bad_line, reason} <- [
          {line(nil, "100"), "credit_memo_line_key_missing"},
          {line("line_7", "100"), "credit_memo_line_key_unstable"},
          {line("line-a", "100") |> Map.put("account_id", "not-a-uuid"),
           "credit_memo_account_id_invalid"},
          {line("line-a", "100")
           |> Map.put("account_id", nil)
           |> Map.put("account_code", "4000"), "credit_memo_account_id_required"}
        ] do
      assert_raise ArgumentError, reason, fn ->
        CreditMemo.build!(payload(%{"lines" => [bad_line]}), nil,
          runtime_dependencies: dependencies(:create)
        )
      end
    end

    assert_raise ArgumentError, "credit_memo_line_key_duplicate", fn ->
      CreditMemo.build!(
        payload(%{"lines" => [line("same", "60"), line("same", "40")]}),
        nil,
        runtime_dependencies: dependencies(:create)
      )
    end
  end

  test "uses stable line identity for reorder, insert, update, and delete write evidence" do
    base =
      payload(%{
        "lines" => [
          line("line-a", "60") |> Map.put("line_number", 1),
          line("line-b", "40") |> Map.put("line_number", 2)
        ]
      })

    reordered = Map.put(base, "lines", Enum.reverse(base["lines"]))

    assert reordered
           |> CreditMemo.build!(base, runtime_dependencies: dependencies(:update))
           |> CreditMemo.write_set(base)
           |> Map.fetch!("lines") == []

    current =
      payload(%{
        "lines" => [
          line("line-a", "55") |> Map.put("line_number", 1),
          line("line-c", "45") |> Map.put("line_number", 3)
        ]
      })

    command =
      CreditMemo.build!(current, base,
        runtime_dependencies: dependencies(:update),
        input_payload: current
      )

    assert Enum.map(CreditMemo.write_set(command, base)["lines"], fn change ->
             {change["line_key"], change["operation"]}
           end) == [{"line-a", "update"}, {"line-b", "remove"}, {"line-c", "add"}]
  end

  test "records approval, application, tombstone, and delete semantics truthfully" do
    base = payload()
    lifecycle_dependencies = dependencies(:update, execution_surface: "not_hook_capable")

    for {action, expected_version, expected_operation} <- [
          {:submit, 3, "replace"},
          {:approve, 3, "replace"},
          {:reject, 3, "replace"},
          {:void, 4, "void"},
          {:delete, 4, "tombstone"},
          {:update_application_balance, 5, "replace"}
        ] do
      command =
        CreditMemo.build!(base, base,
          semantic_action: action,
          runtime_dependencies: lifecycle_dependencies
        )

      assert command["codec_version"] == expected_version
      assert command["operation"] == expected_operation
      assert command["semantic_action"] == Atom.to_string(action)

      assert get_in(command, ["hook_execution", "selection", "execution_surface"]) ==
               "not_hook_capable"

      assert command["application_projection"]["edge_authority"] == "not_claimed"
    end

    forged =
      CreditMemo.build!(base, base,
        semantic_action: :approve,
        runtime_dependencies: lifecycle_dependencies
      )
      |> put_in(["hook_execution", "selection", "execution_surface"], "before_save")

    assert {:unsupported, "credit_memo_command_schema_unsupported"} =
             CreditMemo.classify(forged)

    void =
      CreditMemo.build!(base, base,
        semantic_action: :void,
        runtime_dependencies: lifecycle_dependencies
      )

    assert {:unsupported, "credit_memo_command_schema_unsupported"} =
             void |> Map.put("operation", "tombstone") |> CreditMemo.classify()

    delete =
      CreditMemo.build!(base, base,
        semantic_action: :delete,
        runtime_dependencies: lifecycle_dependencies
      )

    assert {:unsupported, "credit_memo_command_schema_unsupported"} =
             delete |> Map.put("operation", "void") |> CreditMemo.classify()
  end

  test "binds authenticated dependencies reciprocally and rejects tampering" do
    deps = dependencies(:create, accounts: [account_read(@account_id)])
    command = CreditMemo.build!(payload(), nil, runtime_dependencies: deps)
    read_set = CreditMemo.read_set(CreditMemo.target_locator!(payload()), nil, command)

    assert command["hook_execution"] == read_set["hook_execution"]
    assert command["entity_reads"] == read_set["entity_reads"]
    assert command["application_projection"] == read_set["application_projection"]
    assert command["dependency_digest"] == read_set["dependency_digest"]
    assert HookExecutionEvidence.authenticates_stored?(command, read_set, 1)

    tampered =
      put_in(command, ["application_projection", "edge_authority"], "application_edges")

    assert {:unsupported, "credit_memo_dependency_evidence_invalid"} =
             CreditMemo.classify(tampered)

    tampered = Map.put(command, "dependency_digest", String.duplicate("0", 64))

    assert {:unsupported, "credit_memo_dependency_evidence_invalid"} =
             CreditMemo.classify(tampered)
  end

  test "opening commands retain and revalidate exact source evidence" do
    evidence = opening_evidence()

    command =
      CreditMemo.build!(payload(), nil,
        runtime_dependencies: dependencies(:create, accounts: [account_read(@account_id)]),
        source_evidence: evidence
      )

    assert command["codec_version"] == 6
    assert command["source_evidence"] == evidence
    assert CreditMemo.retry_command!(6, command, payload())["source_evidence"] == evidence

    assert CreditMemo.read_set(CreditMemo.target_locator!(payload()), nil, command)[
             "source_evidence"
           ] == evidence

    tampered = put_in(evidence, ["state", "entity", "tenant_id"], Ecto.UUID.generate())

    assert_raise ArgumentError, "opening_balance_source_evidence_invalid", fn ->
      CreditMemo.build!(payload(), nil,
        runtime_dependencies: dependencies(:create, accounts: [account_read(@account_id)]),
        source_evidence: tampered
      )
    end
  end

  test "target identity excludes document, customer, account-code, and line position references" do
    first =
      payload(%{
        "document_number" => "CM-1",
        "customer_id" => "customer-a",
        "lines" => [
          line("line-a", "100")
          |> Map.put("line_number", 1)
          |> Map.put("account_code", "4000")
        ]
      })

    second =
      payload(%{
        "document_number" => "CM-2",
        "customer_id" => "customer-b",
        "lines" => [
          line("line-a", "100")
          |> Map.put("line_number", 99)
          |> Map.put("account_code", nil)
        ]
      })

    assert CreditMemo.target_locator!(first) == CreditMemo.target_locator!(second)

    refute CreditMemo.content_hash(%{document_type: CreditMemo.id(), payload: first}) ==
             CreditMemo.content_hash(%{document_type: CreditMemo.id(), payload: second})
  end

  defp payload(overrides \\ %{}) do
    Map.merge(
      %{
        "id" => nil,
        "source_id" => "credit-memo-1",
        "source_system" => "test",
        "connection_id" => "30000000-0000-0000-0000-000000000001",
        "subsidiary_id" => nil,
        "document_number" => "CM-1",
        "status" => "open",
        "approval_status" => "approved",
        "application_status" => "open",
        "submitted_at" => nil,
        "approved_at" => nil,
        "approved_by" => nil,
        "reason_code" => nil,
        "memo" => nil,
        "currency" => "USD",
        "total_amount" => "100",
        "subtotal" => "100",
        "tax_amount" => "0",
        "discount_amount" => "0",
        "amount_applied" => "0",
        "amount_remaining" => "100",
        "document_date" => "2026-07-26",
        "effective_date" => "2026-07-26",
        "issued_at" => "2026-07-26T00:00:00Z",
        "applied_at" => nil,
        "refunded_at" => nil,
        "customer_id" => nil,
        "invoice_id" => nil,
        "applied_document_currency" => nil,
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
      "description" => "Returned item",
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
      "invoice_line_ref" => nil,
      "reason_code" => nil,
      "return_quantity" => "1",
      "dimensions" => %{},
      "metadata" => %{}
    }
  end

  defp dependencies(action_type, opts \\ []) do
    selection = %{
      "action_type" => Atom.to_string(action_type),
      "entity_type" => "CreditMemo",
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
      "schema_version" => 1
    }

    application_projection = %{
      "amount_applied" => "0",
      "amount_remaining" => "100",
      "application_status" => "open",
      "edge_authority" => "not_claimed",
      "schema_version" => 1
    }

    dependencies = %{
      "application_projection" => application_projection,
      "entity_reads" => entity_reads,
      "hook_execution" => hook_execution
    }

    Map.put(
      dependencies,
      "dependency_digest",
      Digest.component("credit-memo-dependencies", dependencies)
    )
  end

  defp account_read(id) do
    %{
      "connection_id" => nil,
      "entity" => "account",
      "id" => id,
      "reference" => nil,
      "source_id" => "sales-returns",
      "source_system" => "manual",
      "tenant_id" => @tenant_id
    }
  end

  defp opening_evidence do
    source_id = "customer-source"
    as_of_date = "2026-07-26"

    state = %{
      "amount" => "100",
      "as_of_date" => as_of_date,
      "currency" => "USD",
      "entity" => %{
        "entity_id" => @customer_id,
        "entity_type" => "customer",
        "inserted_at" => "2026-07-26T01:02:03.000000Z",
        "source_id" => source_id,
        "source_system" => "manual",
        "tenant_id" => @tenant_id
      },
      "opening_balance_account" => %{
        "account_id" => @account_id,
        "active" => true,
        "slot" => "opening_balance_equity",
        "tenant_id" => @tenant_id,
        "type" => "equity"
      },
      "resource" => "credit_memo",
      "source_command" => %{
        "command_id" =>
          "opening-balance-command:" <>
            Digest.component("opening-balance-source-command", %{
              "amount" => "100",
              "as_of_date" => as_of_date,
              "currency" => "USD",
              "entity_id" => @customer_id,
              "entity_type" => "customer",
              "resource" => "credit_memo",
              "source_id" => source_id,
              "source_system" => "manual"
            }),
        "command_type" => "customer_create",
        "schema_version" => 1
      },
      "source_locator" => %{
        "source_id" => "opening-balance:customer:#{@customer_id}:#{as_of_date}",
        "source_system" => "opening_balance"
      },
      "stable_line_id" => "opening-balance-equity",
      "tenant_id" => @tenant_id
    }

    %{
      "digest" => Digest.component("opening-balance-command-state", state),
      "digest_codec_version" => 1,
      "kind" => "opening_balance_command",
      "schema_version" => 1,
      "state" => state
    }
  end
end
