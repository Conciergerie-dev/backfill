# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.VendorBillTest do
  use ExUnit.Case, async: true

  alias Backfill.Provenance.Codecs.VendorBill

  alias Backfill.Provenance.{
    Digest,
    HookExecutionEvidence,
    RecurringVendorBillOccurrence
  }

  @account_id "10000000-0000-0000-0000-000000000001"
  @other_account_id "10000000-0000-0000-0000-000000000002"
  @tenant_id "20000000-0000-0000-0000-000000000001"
  @vendor_id "30000000-0000-0000-0000-000000000001"

  test "retains authenticated root, lifecycle, payment, recurring, and opening contract versions" do
    assert VendorBill.id() == "finance.vendor_bill"
    assert VendorBill.retained_versions() == [1, 2, 3, 4, 5, 6, 7]
    assert VendorBill.replayable_versions() == [1, 2, 3, 4, 5, 6, 7]
    assert VendorBill.authenticated_versions() == [1, 2, 3, 4, 5, 6, 7]

    assert VendorBill.semantic_actions() == [
             :submit,
             :approve,
             :reject,
             :void,
             :delete,
             :update_payment_balance
           ]

    assert_raise ArgumentError, "vendor_bill_physical_destroy_forbidden", fn ->
      VendorBill.version(:destroy, dependencies(:update))
    end
  end

  test "normalizes numeric, temporal, UUID-case, metadata, and line-order equivalents" do
    first =
      payload(%{
        "total_amount" => 100.0,
        "approved_at" => ~N[2026-07-29 01:02:03.000000],
        "connection_id" => String.upcase(@other_account_id),
        "metadata" => %{"business_class" => "operating", "empty" => %{}},
        "lines" => [line("line-b", 40), line("line-a", 60)]
      })

    second =
      payload(%{
        "total_amount" => Decimal.new("100"),
        "approved_at" => ~U[2026-07-29 01:02:03.000000Z],
        "connection_id" => @other_account_id,
        "metadata" => %{"empty" => %{}, "business_class" => "operating"},
        "lines" => [line("line-a", "60"), line("line-b", "40")]
      })

    normalized = VendorBill.normalize_payload(first)
    assert Enum.map(normalized["lines"], & &1["line_key"]) == ["line-a", "line-b"]
    assert normalized["total_amount"] == "100"
    assert normalized["approved_at"] == "2026-07-29T01:02:03.000000Z"
    assert normalized["connection_id"] == @other_account_id

    assert VendorBill.content_hash(%{document_type: VendorBill.id(), payload: first}) ==
             VendorBill.content_hash(%{document_type: VendorBill.id(), payload: second})
  end

  test "normalization retains exact recurring source evidence" do
    evidence = %{
      "digest" => String.duplicate("a", 64),
      "state" => %{"payload" => %{"total_amount" => "100.00"}}
    }

    normalized =
      payload(%{
        "metadata" => %{
          "recurring_template_evidence" => evidence,
          "total_amount" => "100.00"
        }
      })
      |> VendorBill.normalize_payload()

    assert normalized["metadata"]["recurring_template_evidence"] == evidence
    assert normalized["metadata"]["total_amount"] == "100"
  end

  test "requires stable non-positional line identity and UUID account authority" do
    promoted =
      payload(%{
        "lines" => [
          line("line_1", "100")
          |> Map.put("line_ref", "provider-line-7")
        ]
      })

    command = VendorBill.build!(promoted, nil, runtime_dependencies: dependencies(:create))

    assert get_in(command, ["payload", "lines", Access.at(0), "line_key"]) ==
             "provider-line-7"

    for {bad_payload, reason} <- [
          {payload(%{"lines" => [line(nil, "100")]}), "vendor_bill_line_key_missing"},
          {payload(%{"lines" => [line("line_7", "100")]}), "vendor_bill_line_key_unstable"},
          {payload(%{"lines" => [line("line-a", "100") |> Map.put("account_id", "bad")]}),
           "vendor_bill_account_id_invalid"},
          {payload(%{
             "lines" => [
               line("line-a", "100")
               |> Map.put("account_id", nil)
               |> Map.put("account_code", "5000")
             ]
           }), "vendor_bill_account_id_required"},
          {payload(%{
             "lines" => [
               line("line-a", "100")
               |> Map.put("account_id", nil)
               |> Map.put("detail", %{"account_id" => "bad"})
             ]
           }), "vendor_bill_account_id_invalid"}
        ] do
      assert_raise ArgumentError, reason, fn ->
        VendorBill.build!(bad_payload, nil, runtime_dependencies: dependencies(:create))
      end
    end

    assert_raise ArgumentError, "vendor_bill_line_key_duplicate", fn ->
      VendorBill.build!(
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
           |> VendorBill.build!(base, runtime_dependencies: dependencies(:update))
           |> VendorBill.write_set(base)
           |> Map.fetch!("lines") == []

    current =
      payload(%{
        "lines" => [
          line("line-a", "55") |> Map.put("line_number", 1),
          line("line-c", "45") |> Map.put("line_number", 3)
        ]
      })

    command =
      VendorBill.build!(current, base,
        runtime_dependencies: dependencies(:update),
        input_payload: current
      )

    assert Enum.map(VendorBill.write_set(command, base)["lines"], fn change ->
             {change["line_key"], change["operation"]}
           end) == [{"line-a", "update"}, {"line-b", "remove"}, {"line-c", "add"}]
  end

  test "binds hook, vendor, account, and payment projection evidence reciprocally" do
    deps = dependencies(:create)
    command = VendorBill.build!(payload(), nil, runtime_dependencies: deps)
    read_set = VendorBill.read_set(VendorBill.target_locator!(payload()), nil, command)

    assert command["hook_execution"] == read_set["hook_execution"]
    assert command["entity_reads"] == read_set["entity_reads"]
    assert command["payment_projection"] == read_set["payment_projection"]
    assert command["dependency_digest"] == read_set["dependency_digest"]
    assert HookExecutionEvidence.authenticates_stored?(command, read_set, 1)

    forged =
      put_in(command, ["entity_reads", "accounts", Access.at(0), "id"], Ecto.UUID.generate())

    assert {:unsupported, "vendor_bill_dependency_evidence_invalid"} =
             VendorBill.classify(forged)

    forged = Map.put(command, "dependency_digest", String.duplicate("0", 64))

    assert {:unsupported, "vendor_bill_dependency_evidence_invalid"} =
             VendorBill.classify(forged)
  end

  test "payment balance commands require reciprocal server authority" do
    deps = dependencies(:update, execution_surface: "not_hook_capable")

    assert_raise ArgumentError, "vendor_bill_payment_evidence_required", fn ->
      VendorBill.build!(payload(), payload(),
        semantic_action: :update_payment_balance,
        runtime_dependencies: deps
      )
    end

    authority_state = %{
      "application_id" => Ecto.UUID.generate(),
      "source_document_id" => Ecto.UUID.generate(),
      "source_document_type" => "finance.bill_payment",
      "target_locator" => VendorBill.target_locator!(payload())
    }

    authority = %{
      "digest" => Digest.component("vendor-bill-payment-authority", authority_state),
      "kind" => "vendor_bill_payment_authority",
      "schema_version" => 1,
      "state" => authority_state
    }

    command =
      VendorBill.build!(payload(), payload(),
        semantic_action: :update_payment_balance,
        runtime_dependencies: deps,
        atomic_companion_evidence: authority
      )

    assert command["codec_version"] == 5
    assert command["semantic_action"] == "update_payment_balance"
    assert command["payment_evidence"]["kind"] == "vendor_bill_payment"

    read_set = VendorBill.read_set(VendorBill.target_locator!(payload()), nil, command)
    assert read_set["payment_evidence"] == command["payment_evidence"]
  end

  test "recurring and opening commands retain and revalidate source evidence" do
    template_id = Ecto.UUID.generate()
    scheduled_at = ~U[2026-07-29 01:02:03.000000Z]

    recurring_state = %{
      "end_date" => nil,
      "end_type" => "never",
      "entity_type" => "vendor_bill",
      "last_run_at" => nil,
      "max_occurrences" => nil,
      "mode" => "scheduled",
      "next_run_at" => DateTime.to_iso8601(scheduled_at),
      "occurrence_count" => 0,
      "payload" => %{},
      "schedule" => "* * * * *",
      "scheduled_at" => DateTime.to_iso8601(scheduled_at),
      "source_locator" => RecurringVendorBillOccurrence.source_locator(template_id, scheduled_at),
      "source_locator_rule" => "template_uuid+scheduled_at_microseconds",
      "start_date" => nil,
      "template_active" => true,
      "template_id" => template_id,
      "tenant_id" => @tenant_id,
      "timezone" => "Etc/UTC"
    }

    recurring_evidence = %{
      "digest" => Digest.component("recurring-vendor-bill-template-state", recurring_state),
      "digest_codec_version" => 1,
      "kind" => "recurring_vendor_bill_template",
      "schema_version" => 1,
      "state" => recurring_state
    }

    recurring =
      VendorBill.build!(payload(), nil,
        runtime_dependencies: dependencies(:create),
        source_evidence: recurring_evidence
      )

    assert recurring["codec_version"] == 6
    assert recurring["source_evidence"] == recurring_evidence

    assert VendorBill.read_set(VendorBill.target_locator!(payload()), nil, recurring)[
             "source_evidence"
           ] == recurring_evidence

    tampered_recurring = put_in(recurring_evidence, ["state", "entity_type"], "invoice")

    assert_raise ArgumentError, "recurring_vendor_bill_source_evidence_invalid", fn ->
      VendorBill.build!(payload(), nil,
        runtime_dependencies: dependencies(:create),
        source_evidence: tampered_recurring
      )
    end

    opening_evidence = opening_evidence()

    opening =
      VendorBill.build!(payload(), nil,
        runtime_dependencies: dependencies(:create),
        source_evidence: opening_evidence
      )

    assert opening["codec_version"] == 7
    assert opening["source_evidence"] == opening_evidence
    assert VendorBill.retry_command!(7, opening, payload())["source_evidence"] == opening_evidence

    assert VendorBill.read_set(VendorBill.target_locator!(payload()), nil, opening)[
             "source_evidence"
           ] == opening_evidence

    tampered_opening = put_in(opening_evidence, ["state", "amount"], "101")

    assert_raise ArgumentError, "opening_balance_source_evidence_invalid", fn ->
      VendorBill.build!(payload(), nil,
        runtime_dependencies: dependencies(:create),
        source_evidence: tampered_opening
      )
    end
  end

  test "records lifecycle, void, and delete-as-tombstone operations" do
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
        VendorBill.build!(base, base,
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
        "source_id" => "vendor-bill-1",
        "source_system" => "test",
        "connection_id" => @other_account_id,
        "subsidiary_id" => nil,
        "document_number" => "VB-1",
        "status" => "draft",
        "approval_status" => "draft",
        "payment_status" => "unpaid",
        "submitted_at" => nil,
        "approved_at" => nil,
        "approved_by" => nil,
        "memo" => nil,
        "currency" => "USD",
        "total_amount" => "100",
        "subtotal" => "100",
        "tax_amount" => "0",
        "discount_amount" => "0",
        "amount_paid" => "0",
        "amount_remaining" => "100",
        "document_date" => "2026-07-29",
        "effective_date" => "2026-07-29",
        "bill_date" => "2026-07-29",
        "due_date" => "2026-08-29",
        "paid_date" => nil,
        "vendor_id" => @vendor_id,
        "purchase_order_id" => nil,
        "is_1099_eligible" => false,
        "form_1099_type" => nil,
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
      "description" => "Office supplies",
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
      "billable" => false,
      "customer_id" => nil,
      "dimensions" => %{},
      "metadata" => %{}
    }
  end

  defp dependencies(action_type, opts \\ []) do
    selection = %{
      "action_type" => Atom.to_string(action_type),
      "entity_type" => "VendorBill",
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
      "accounts" => [entity_read(@account_id, "account")],
      "vendor" => entity_read(@vendor_id, "vendor", @vendor_id),
      "schema_version" => 1
    }

    payment_projection = %{
      "amount_paid" => "0",
      "amount_remaining" => "100",
      "payment_status" => "unpaid",
      "edge_authority" => "not_claimed",
      "schema_version" => 1
    }

    dependencies = %{
      "payment_projection" => payment_projection,
      "entity_reads" => entity_reads,
      "hook_execution" => hook_execution
    }

    Map.put(
      dependencies,
      "dependency_digest",
      Digest.component("vendor-bill-dependencies", dependencies)
    )
  end

  defp opening_evidence do
    source_id = "vendor-source"
    as_of_date = "2026-07-29"

    state = %{
      "amount" => "100",
      "as_of_date" => as_of_date,
      "currency" => "USD",
      "entity" => %{
        "entity_id" => @vendor_id,
        "entity_type" => "vendor",
        "inserted_at" => "2026-07-29T01:02:03.000000Z",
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
      "resource" => "vendor_bill",
      "source_command" => %{
        "command_id" =>
          "opening-balance-command:" <>
            Digest.component("opening-balance-source-command", %{
              "amount" => "100",
              "as_of_date" => as_of_date,
              "currency" => "USD",
              "entity_id" => @vendor_id,
              "entity_type" => "vendor",
              "resource" => "vendor_bill",
              "source_id" => source_id,
              "source_system" => "manual"
            }),
        "command_type" => "vendor_create",
        "schema_version" => 1
      },
      "source_locator" => %{
        "source_id" => "opening-balance:vendor:#{@vendor_id}:#{as_of_date}",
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

  defp entity_read(id, entity, reference \\ nil) do
    %{
      "connection_id" => nil,
      "entity" => entity,
      "id" => id,
      "reference" => reference,
      "reference_domain" => if(reference, do: "id"),
      "source_id" => entity,
      "source_system" => "manual",
      "tenant_id" => @tenant_id
    }
  end
end
