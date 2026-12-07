# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.VendorCreditTest do
  use ExUnit.Case, async: true

  alias Backfill.Provenance.Codecs.VendorCredit
  alias Backfill.Provenance.{Digest, HookExecutionEvidence}

  @account_id "10000000-0000-0000-0000-000000000001"
  @tenant_id "20000000-0000-0000-0000-000000000001"
  @vendor_id "30000000-0000-0000-0000-000000000001"

  test "retains authenticated create, update, lifecycle, application, and opening-balance codecs" do
    assert VendorCredit.id() == "finance.vendor_credit"
    assert VendorCredit.retained_versions() == [1, 2, 3, 4, 5, 6]
    assert VendorCredit.replayable_versions() == [1, 2, 3, 4, 5, 6]
    assert VendorCredit.authenticated_versions() == [1, 2, 3, 4, 5, 6]

    assert VendorCredit.semantic_actions() == [
             :submit,
             :approve,
             :reject,
             :void,
             :delete,
             :update_application_balance
           ]

    assert_raise ArgumentError, "vendor_credit_physical_destroy_forbidden", fn ->
      VendorCredit.version(:destroy, dependencies(:update))
    end
  end

  test "normalizes stable line and UUID account identity while preserving business metadata" do
    first =
      payload(%{
        "total_amount" => 100.0,
        "amount_applied" => 25,
        "amount_remaining" => "75.000",
        "approved_at" => ~N[2026-07-26 01:02:03.000000],
        "lines" => [
          line("line-b", 40.0),
          line("line-a", 60) |> Map.put("account_id", String.upcase(@account_id))
        ]
      })

    second =
      payload(%{
        "total_amount" => Decimal.new("100"),
        "amount_applied" => "25",
        "amount_remaining" => Decimal.new("75"),
        "approved_at" => ~U[2026-07-26 01:02:03.000000Z],
        "lines" => [
          line("line-a", "60") |> Map.put("account_id", @account_id),
          line("line-b", Decimal.new("40"))
        ]
      })

    normalized = VendorCredit.normalize_payload(first)
    assert Enum.map(normalized["lines"], & &1["line_key"]) == ["line-a", "line-b"]
    assert normalized["amount_applied"] == "25"
    assert normalized["approved_at"] == "2026-07-26T01:02:03.000000Z"
    assert get_in(normalized, ["lines", Access.at(0), "account_id"]) == @account_id

    assert VendorCredit.content_hash(%{document_type: VendorCredit.id(), payload: first}) ==
             VendorCredit.content_hash(%{document_type: VendorCredit.id(), payload: second})

    changed = put_in(second, ["metadata", "business_reference"], "credit-2")

    refute VendorCredit.content_hash(%{document_type: VendorCredit.id(), payload: first}) ==
             VendorCredit.content_hash(%{document_type: VendorCredit.id(), payload: changed})
  end

  test "promotes provider line refs and rejects positional, duplicate, and account-code identity" do
    promoted =
      payload(%{
        "lines" => [
          line("line_1", "100")
          |> Map.put("line_ref", "provider-line-7")
          |> Map.put("account_code", nil)
        ]
      })

    command =
      VendorCredit.build!(promoted, nil,
        runtime_dependencies: dependencies(:create, accounts: [account_read(@account_id)])
      )

    assert get_in(command, ["payload", "lines", Access.at(0), "line_key"]) ==
             "provider-line-7"

    for {bad_line, reason} <- [
          {line(nil, "100"), "vendor_credit_line_key_missing"},
          {line("line_7", "100"), "vendor_credit_line_key_unstable"},
          {line("line-a", "100") |> Map.put("account_id", "not-a-uuid"),
           "vendor_credit_account_id_invalid"},
          {line("line-a", "100")
           |> Map.put("account_id", nil)
           |> Map.put("account_code", "4000"), "vendor_credit_account_id_required"}
        ] do
      assert_raise ArgumentError, reason, fn ->
        VendorCredit.build!(payload(%{"lines" => [bad_line]}), nil,
          runtime_dependencies: dependencies(:create)
        )
      end
    end

    assert_raise ArgumentError, "vendor_credit_line_key_duplicate", fn ->
      VendorCredit.build!(
        payload(%{"lines" => [line("same", "60"), line("same", "40")]}),
        nil,
        runtime_dependencies: dependencies(:create)
      )
    end
  end

  test "records lifecycle, application, void, and tombstone semantics truthfully" do
    base = payload()
    deps = dependencies(:update, execution_surface: "not_hook_capable")

    for {action, expected_version, expected_operation} <- [
          {:submit, 3, "replace"},
          {:approve, 3, "replace"},
          {:reject, 3, "replace"},
          {:void, 4, "void"},
          {:delete, 4, "tombstone"},
          {:update_application_balance, 5, "replace"}
        ] do
      command =
        VendorCredit.build!(base, base,
          semantic_action: action,
          runtime_dependencies: deps
        )

      assert command["codec_version"] == expected_version
      assert command["operation"] == expected_operation
      assert command["semantic_action"] == Atom.to_string(action)
      assert command["application_projection"]["edge_authority"] == "not_claimed"
    end
  end

  test "binds dependency and application authority evidence reciprocally" do
    command =
      VendorCredit.build!(payload(), nil,
        runtime_dependencies: dependencies(:create, accounts: [account_read(@account_id)])
      )

    read_set = VendorCredit.read_set(VendorCredit.target_locator!(payload()), nil, command)
    assert command["hook_execution"] == read_set["hook_execution"]
    assert command["entity_reads"] == read_set["entity_reads"]
    assert command["application_projection"] == read_set["application_projection"]
    assert command["dependency_digest"] == read_set["dependency_digest"]
    assert HookExecutionEvidence.authenticates_stored?(command, read_set, 1)

    state = %{
      "action" => "apply",
      "allocations" => [],
      "base_allocations" => [],
      "root_action" => "update",
      "target_locator" => VendorCredit.target_locator!(payload()),
      "tenant_id" => @tenant_id
    }

    authority = %{
      "digest" => Digest.component("vendor-credit-application-authority", state),
      "kind" => "vendor_credit_application_authority",
      "schema_version" => 1,
      "state" => state
    }

    application =
      VendorCredit.build!(payload(), payload(),
        semantic_action: :update_application_balance,
        runtime_dependencies: dependencies(:update, execution_surface: "not_hook_capable"),
        atomic_companion_evidence: authority
      )

    assert application["application_evidence"]["kind"] == "vendor_credit_application"

    assert application["application_evidence"] ==
             VendorCredit.read_set(VendorCredit.target_locator!(payload()), nil, application)[
               "application_evidence"
             ]
  end

  test "opening-balance envelope is byte-for-canonical-byte in command and read set" do
    evidence = opening_balance_evidence()

    command =
      VendorCredit.build!(opening_balance_payload(), nil,
        runtime_dependencies:
          dependencies(:create,
            accounts: [account_read(@account_id)]
          ),
        source_evidence: evidence
      )

    assert command["codec_version"] == 6
    assert command["source_evidence"] == evidence
    refute Map.has_key?(command, "application_evidence")

    read_set =
      VendorCredit.read_set(
        VendorCredit.target_locator!(opening_balance_payload()),
        nil,
        command
      )

    assert read_set["source_evidence"] == evidence

    assert VendorCredit.retry_command!(6, command, opening_balance_payload())[
             "source_evidence"
           ] == evidence
  end

  test "opening-balance evidence rejects altered digest, account, line amount, and locator" do
    payload = opening_balance_payload()
    evidence = opening_balance_evidence()
    deps = dependencies(:create, accounts: [account_read(@account_id)])

    forged_source_command =
      put_in(evidence, ["state", "source_command", "command_id"], "forged")

    forged_source_command =
      put_in(
        forged_source_command,
        ["digest"],
        Digest.component("opening-balance-command-state", forged_source_command["state"])
      )

    invalid_cases = [
      put_in(evidence, ["digest"], String.duplicate("0", 64)),
      put_in(evidence, ["state", "opening_balance_account", "account_id"], Ecto.UUID.generate()),
      put_in(evidence, ["state", "source_locator", "source_id"], "opening-balance:forged"),
      forged_source_command
    ]

    for invalid <- invalid_cases do
      assert_raise ArgumentError, "vendor_credit_opening_balance_source_evidence_invalid", fn ->
        VendorCredit.build!(payload, nil,
          runtime_dependencies: deps,
          source_evidence: invalid
        )
      end
    end

    assert_raise ArgumentError, "vendor_credit_opening_balance_source_evidence_invalid", fn ->
      VendorCredit.build!(
        put_in(payload, ["lines", Access.at(0), "amount"], "99"),
        nil,
        runtime_dependencies: deps,
        source_evidence: evidence
      )
    end
  end

  defp opening_balance_evidence do
    state = %{
      "tenant_id" => @tenant_id,
      "resource" => "vendor_credit",
      "amount" => "100",
      "currency" => "USD",
      "as_of_date" => "2026-07-26",
      "entity" => %{
        "entity_type" => "vendor",
        "entity_id" => @vendor_id,
        "tenant_id" => @tenant_id,
        "source_system" => "manual",
        "source_id" => "vendor-1",
        "inserted_at" => "2026-07-26T00:00:00.000000Z"
      },
      "source_command" => %{
        "schema_version" => 1,
        "command_type" => "vendor_create",
        "command_id" =>
          "opening-balance-command:" <>
            Digest.component("opening-balance-source-command", %{
              "amount" => "100",
              "as_of_date" => "2026-07-26",
              "currency" => "USD",
              "entity_id" => @vendor_id,
              "entity_type" => "vendor",
              "resource" => "vendor_credit",
              "source_id" => "vendor-1",
              "source_system" => "manual"
            })
      },
      "opening_balance_account" => %{
        "account_id" => @account_id,
        "tenant_id" => @tenant_id,
        "slot" => "opening_balance_equity",
        "active" => true,
        "type" => "equity"
      },
      "source_locator" => %{
        "source_system" => "opening_balance",
        "source_id" => "opening-balance:vendor:#{@vendor_id}:2026-07-26"
      },
      "stable_line_id" => "opening-balance-equity"
    }

    %{
      "digest" => Digest.component("opening-balance-command-state", state),
      "digest_codec_version" => 1,
      "kind" => "opening_balance_command",
      "schema_version" => 1,
      "state" => state
    }
  end

  defp opening_balance_payload do
    payload(%{
      "source_system" => "opening_balance",
      "source_id" => "opening-balance:vendor:#{@vendor_id}:2026-07-26",
      "connection_id" => nil,
      "vendor_id" => @vendor_id,
      "document_date" => "2026-07-26",
      "effective_date" => "2026-07-26",
      "credit_date" => "2026-07-26",
      "lines" => [line("opening-balance-equity", "100")]
    })
  end

  defp payload(overrides \\ %{}) do
    Map.merge(
      %{
        "source_id" => "vendor-credit-1",
        "source_system" => "test",
        "connection_id" => "40000000-0000-0000-0000-000000000001",
        "document_number" => "VC-1",
        "status" => "approved",
        "approval_status" => "approved",
        "application_status" => "open",
        "currency" => "USD",
        "total_amount" => "100",
        "subtotal" => "100",
        "tax_amount" => "0",
        "discount_amount" => "0",
        "amount_applied" => "0",
        "amount_remaining" => "100",
        "document_date" => "2026-07-26",
        "effective_date" => "2026-07-26",
        "credit_date" => "2026-07-26",
        "vendor_id" => @vendor_id,
        "billing_address" => %{},
        "shipping_address" => %{},
        "lines" => [line("line-a", "100")],
        "dimensions" => %{},
        "metadata" => %{"business_reference" => "credit-1"}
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
      "description" => "Vendor credit",
      "amount" => amount,
      "currency" => "USD",
      "quantity" => "1",
      "unit_amount" => amount,
      "account_id" => @account_id,
      "account_code" => nil,
      "tax_amount" => "0",
      "taxable_amount" => amount,
      "tax_rate" => "0",
      "discount_amount" => "0",
      "dimensions" => %{},
      "metadata" => %{}
    }
  end

  defp dependencies(action_type, opts \\ []) do
    selection = %{
      "action_type" => Atom.to_string(action_type),
      "entity_type" => "VendorCredit",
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
      "vendor" => nil,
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
      Digest.component("vendor-credit-dependencies", dependencies)
    )
  end

  defp account_read(id) do
    %{
      "connection_id" => nil,
      "entity" => "account",
      "id" => id,
      "reference" => nil,
      "source_id" => "opening-balance-equity",
      "source_system" => "manual",
      "tenant_id" => @tenant_id
    }
  end
end
