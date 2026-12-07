# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.DepositTest do
  use ExUnit.Case, async: true

  alias Backfill.Provenance.Codecs.Deposit
  alias Backfill.Provenance.{Digest, HookExecutionEvidence}

  @bank_account_id "10000000-0000-0000-0000-000000000001"
  @income_account_id "10000000-0000-0000-0000-000000000002"
  @customer_id "30000000-0000-0000-0000-000000000001"
  @payment_id "40000000-0000-0000-0000-000000000001"
  @tenant_id "20000000-0000-0000-0000-000000000001"

  test "retains authenticated create, update, void, and tombstone versions" do
    assert Deposit.id() == "finance.deposit"
    assert Deposit.retained_versions() == [1, 2, 3]
    assert Deposit.replayable_versions() == [1, 2, 3]
    assert Deposit.authenticated_versions() == [1, 2, 3]
    assert Deposit.semantic_actions() == [:void, :delete]

    assert_raise ArgumentError, "deposit_physical_destroy_forbidden", fn ->
      Deposit.version(:destroy, dependencies(payload(), :update))
    end
  end

  test "normalizes Deposit fields, UUIDs, line aliases, and stable line order" do
    first =
      payload(%{
        "total_amount" => 100.0,
        "deposit_date" => ~D[2026-07-31],
        "deposit_to_account_id" => String.upcase(@bank_account_id),
        "lines" => nil,
        "line_items" => [other_line("line-b", 40), other_line("line-a", 60)]
      })

    second =
      payload(%{
        "total_amount" => Decimal.new("100"),
        "deposit_date" => "2026-07-31",
        "lines" => nil,
        "line_items" => [other_line("line-a", "60"), other_line("line-b", "40")]
      })

    normalized = Deposit.normalize_payload(first)

    assert Enum.map(normalized["lines"], & &1["line_key"]) == ["line-a", "line-b"]
    assert normalized["total_amount"] == "100"
    assert normalized["deposit_date"] == "2026-07-31"
    assert normalized["deposit_to_account_id"] == @bank_account_id
    refute Map.has_key?(normalized, "line_items")

    assert Deposit.content_hash(%{document_type: Deposit.id(), payload: first}) ==
             Deposit.content_hash(%{document_type: Deposit.id(), payload: second})
  end

  test "requires stable non-positional line identity and UUID account authority" do
    promoted =
      payload(%{
        "lines" => [
          other_line("line_1", "100")
          |> Map.put("line_ref", "provider-deposit-line-7")
        ]
      })

    command =
      Deposit.build!(promoted, nil, runtime_dependencies: dependencies(promoted, :create))

    assert get_in(command, ["payload", "lines", Access.at(0), "line_key"]) ==
             "provider-deposit-line-7"

    for {bad_payload, reason} <- [
          {payload(%{"lines" => [other_line(nil, "100")]}), "deposit_line_key_missing"},
          {payload(%{"lines" => [other_line("line_7", "100")]}), "deposit_line_key_unstable"},
          {payload(%{"deposit_to_account_id" => "bad"}), "deposit_account_id_invalid"},
          {payload(%{
             "deposit_to_account_id" => nil,
             "deposit_to_account_code" => "1000"
           }), "deposit_account_id_required"},
          {payload(%{"lines" => [other_line("line-a", "100", account_id: nil)]}),
           "deposit_line_account_id_required"}
        ] do
      assert_raise ArgumentError, reason, fn ->
        Deposit.build!(bad_payload, nil, runtime_dependencies: dependencies(bad_payload, :create))
      end
    end

    duplicate =
      payload(%{"lines" => [other_line("same", "60"), other_line("same", "40")]})

    assert_raise ArgumentError, "deposit_line_key_duplicate", fn ->
      Deposit.build!(duplicate, nil, runtime_dependencies: dependencies(duplicate, :create))
    end
  end

  test "binds exact account, customer, source-document head, and assignment reads" do
    deposit =
      payload(%{
        "lines" => [
          payment_line("payment-assignment-1", "100", @payment_id, @customer_id)
        ]
      })

    deps = dependencies(deposit, :create)
    command = Deposit.build!(deposit, nil, runtime_dependencies: deps)
    read_set = Deposit.read_set(Deposit.target_locator!(deposit), nil, command)

    assert command["entity_reads"] == read_set["entity_reads"]
    assert command["bank_linkage"] == read_set["bank_linkage"]
    assert command["dependency_digest"] == read_set["dependency_digest"]
    assert HookExecutionEvidence.authenticates_stored?(command, read_set, 1)

    source_read = command["entity_reads"]["source_documents"] |> List.first()
    assert source_read["assignment_id"] == "payment-assignment-1"
    assert source_read["id"] == @payment_id
    assert source_read["version_sequence"] == 3

    forged =
      put_in(command, ["entity_reads", "source_documents", Access.at(0), "version_id"], nil)

    assert {:unsupported, "deposit_dependency_evidence_invalid"} = Deposit.classify(forged)

    mismatched =
      put_in(
        command,
        ["entity_reads", "source_documents", Access.at(0), "assignment_id"],
        "different-line"
      )

    assert {:conflict_required, "deposit_entity_reads_mismatch"} =
             Deposit.classify(mismatched)
  end

  test "write evidence is stable across reorder and keyed for insert update and delete" do
    base =
      payload(%{
        "lines" => [
          other_line("line-a", "60") |> Map.put("line_number", 1),
          other_line("line-b", "40") |> Map.put("line_number", 2)
        ]
      })

    reordered = Map.put(base, "lines", Enum.reverse(base["lines"]))

    assert reordered
           |> Deposit.build!(base, runtime_dependencies: dependencies(reordered, :update))
           |> Deposit.write_set(base)
           |> Map.fetch!("lines") == []

    current =
      payload(%{
        "lines" => [
          other_line("line-a", "55") |> Map.put("line_number", 1),
          other_line("line-c", "45") |> Map.put("line_number", 3)
        ]
      })

    command =
      Deposit.build!(current, base,
        runtime_dependencies: dependencies(current, :update),
        input_payload: current
      )

    assert Enum.map(Deposit.write_set(command, base)["lines"], fn change ->
             {change["line_key"], change["operation"]}
           end) == [{"line-a", "update"}, {"line-b", "remove"}, {"line-c", "add"}]
  end

  test "records authoritative void and delete operations with unlinked bank disposition" do
    base = payload()

    for {action, operation} <- [{:void, "void"}, {:delete, "tombstone"}] do
      deps = dependencies(base, :update, execution_surface: "not_hook_capable")

      command =
        Deposit.build!(base, base,
          semantic_action: action,
          runtime_dependencies: deps
        )

      assert command["codec_version"] == 3
      assert command["operation"] == operation
      assert command["semantic_action"] == Atom.to_string(action)

      assert command["bank_linkage"] == %{
               "authority" => "ordinary_unlinked_only",
               "bank_transaction_id" => nil,
               "schema_version" => 1
             }
    end
  end

  defp payload(overrides \\ %{}) do
    Map.merge(
      %{
        "id" => nil,
        "source_id" => "deposit-1",
        "source_system" => "test",
        "connection_id" => "50000000-0000-0000-0000-000000000001",
        "subsidiary_id" => nil,
        "document_number" => "DEP-1",
        "status" => "pending",
        "currency" => "USD",
        "total_amount" => "100",
        "deposit_date" => "2026-07-31",
        "memo" => nil,
        "deposit_to_account_id" => @bank_account_id,
        "deposit_to_account_code" => nil,
        "cashback_amount" => "0",
        "cashback_account_id" => nil,
        "cashback_memo" => nil,
        "lines" => [other_line("line-a", "100")],
        "dimensions" => %{},
        "metadata" => %{}
      },
      overrides
    )
  end

  defp other_line(key, amount, opts \\ []) do
    line(key, amount, %{
      "source_document_type" => "other",
      "source_document_id" => nil,
      "customer_id" => nil,
      "account_id" => Keyword.get(opts, :account_id, @income_account_id)
    })
  end

  defp payment_line(key, amount, payment_id, customer_id) do
    line(key, amount, %{
      "source_document_type" => "payment",
      "source_document_id" => payment_id,
      "customer_id" => customer_id,
      "account_id" => nil
    })
  end

  defp line(key, amount, overrides) do
    Map.merge(
      %{
        "line_number" => 1,
        "line_key" => key,
        "line_ref" => nil,
        "source_document_number" => nil,
        "amount" => amount,
        "currency" => "USD",
        "account_code" => nil,
        "description" => "Deposit line",
        "payment_method" => nil,
        "check_number" => nil,
        "reference_number" => nil,
        "dimensions" => %{},
        "metadata" => %{}
      },
      overrides
    )
  end

  defp dependencies(deposit, action_type, opts \\ []) do
    normalized = Deposit.normalize_payload(deposit)

    selection = %{
      "action_type" => Atom.to_string(action_type),
      "entity_type" => "Deposit",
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

    lines = normalized["lines"]

    account_ids =
      [normalized["deposit_to_account_id"], normalized["cashback_account_id"]] ++
        Enum.map(lines, & &1["account_id"])

    accounts =
      account_ids
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.uniq()
      |> Enum.map(&entity_read(&1, "account"))

    customers =
      lines
      |> Enum.map(& &1["customer_id"])
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.uniq()
      |> Enum.map(&entity_read(&1, "customer"))

    source_documents =
      lines
      |> Enum.filter(&(&1["source_document_type"] in ~w(payment sales_receipt)))
      |> Enum.map(&source_document_read/1)

    entity_reads = %{
      "accounts" => accounts,
      "customers" => customers,
      "source_documents" => source_documents,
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
      Digest.component("deposit-dependencies", dependencies)
    )
  end

  defp entity_read(id, entity) do
    %{
      "connection_id" => nil,
      "entity" => entity,
      "id" => id,
      "reference" => nil,
      "source_id" => "#{entity}-source",
      "source_system" => "manual",
      "tenant_id" => @tenant_id
    }
  end

  defp source_document_read(line) do
    entity = line["source_document_type"]

    %{
      "assignment_id" => line["line_key"],
      "content_hash" => String.duplicate("a", 64),
      "document_type" => "finance.#{entity}",
      "entity" => entity,
      "id" => line["source_document_id"],
      "reference" => line["source_document_id"],
      "reference_domain" => "id",
      "source_id" => "#{entity}-source",
      "source_system" => "manual",
      "tenant_id" => @tenant_id,
      "version_id" => "60000000-0000-0000-0000-000000000001",
      "version_sequence" => 3
    }
  end
end
