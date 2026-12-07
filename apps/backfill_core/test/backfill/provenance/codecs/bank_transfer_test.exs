# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.BankTransferTest do
  use ExUnit.Case, async: true

  alias Backfill.Provenance.Codecs.BankTransfer
  alias Backfill.Provenance.{Digest, HookExecutionEvidence}

  @from_account_id "10000000-0000-0000-0000-000000000001"
  @to_account_id "10000000-0000-0000-0000-000000000002"
  @residual_account_id "10000000-0000-0000-0000-000000000003"
  @tenant_id "20000000-0000-0000-0000-000000000001"

  test "retains only authenticated create, update, approval, and tombstone versions" do
    assert BankTransfer.id() == "finance.bank_transfer"
    assert BankTransfer.retained_versions() == [1, 2, 3, 4]
    assert BankTransfer.replayable_versions() == [1, 2, 3, 4]
    assert BankTransfer.authenticated_versions() == [1, 2, 3, 4]
    assert BankTransfer.semantic_actions() == [:approve, :void, :delete]
  end

  test "normalizes equal money, dates, currency, UUIDs, and presentation provenance" do
    first =
      payload(%{
        "amount" => "100.00",
        "currency" => "usd",
        "destination_amount" => nil,
        "destination_currency" => nil,
        "exchange_rate" => nil,
        "transfer_date" => ~D[2026-07-31],
        "metadata" => %{
          "backfill" => %{"provenance" => %{"provider_event_id" => "event-a"}},
          "business_class" => "treasury"
        }
      })

    second =
      payload(%{
        "amount" => Decimal.new("100"),
        "currency" => "USD",
        "destination_amount" => "100.000",
        "destination_currency" => "USD",
        "exchange_rate" => Decimal.new("1.00"),
        "transfer_date" => "2026-07-31",
        "metadata" => %{
          "backfill" => %{"provenance" => %{"provider_event_id" => "event-b"}},
          "business_class" => "treasury"
        }
      })

    normalized = BankTransfer.normalize_payload(first)

    assert normalized["amount"] == "100"
    assert normalized["destination_amount"] == "100"
    assert normalized["destination_currency"] == "USD"
    assert normalized["exchange_rate"] == "1"
    assert normalized["transfer_date"] == "2026-07-31"

    assert BankTransfer.content_hash(%{document_type: BankTransfer.id(), payload: first}) ==
             BankTransfer.content_hash(%{document_type: BankTransfer.id(), payload: second})
  end

  test "requires distinct authoritative account UUIDs and never promotes codes" do
    assert_raise ArgumentError, "bank_transfer_from_account_id_required", fn ->
      BankTransfer.build!(
        payload(%{"from_account_id" => nil, "from_account_code" => "1010"}),
        nil,
        runtime_dependencies: dependencies(:create)
      )
    end

    assert_raise ArgumentError, "bank_transfer_to_account_id_invalid", fn ->
      BankTransfer.build!(
        payload(%{"to_account_id" => "not-a-uuid"}),
        nil,
        runtime_dependencies: dependencies(:create)
      )
    end

    assert_raise ArgumentError, "bank_transfer_accounts_must_be_distinct", fn ->
      BankTransfer.build!(
        payload(%{"to_account_id" => @from_account_id}),
        nil,
        runtime_dependencies: dependencies(:create)
      )
    end

    assert_raise ArgumentError, "bank_transfer_residual_account_must_be_distinct", fn ->
      BankTransfer.build!(
        cross_currency_payload(%{"residual_account_id" => @from_account_id}),
        nil,
        runtime_dependencies: dependencies(:create)
      )
    end
  end

  test "binds both account roles and exact accepted cross-currency authority" do
    payload = cross_currency_payload()

    entity_reads = %{
      "from_account" => account_read(@from_account_id, "from"),
      "to_account" => account_read(@to_account_id, "to"),
      "residual_account" => account_read(@residual_account_id, "residual"),
      "fx" => BankTransfer.fx_evidence(payload),
      "schema_version" => 1
    }

    command =
      BankTransfer.build!(payload, nil, runtime_dependencies: dependencies(:create, entity_reads))

    read_set = BankTransfer.read_set(BankTransfer.target_locator!(payload), nil, command)

    assert command["entity_reads"] == entity_reads
    assert read_set["entity_reads"] == entity_reads

    assert command["entity_reads"]["fx"] == %{
             "authority" => "accepted_input",
             "destination_amount" => "80",
             "destination_currency" => "EUR",
             "exchange_rate" => "0.8",
             "mode" => "cross_currency",
             "source_amount" => "100",
             "source_currency" => "USD",
             "transfer_date" => "2026-07-31"
           }

    assert HookExecutionEvidence.authenticates_stored?(command, read_set, 1)

    tampered = put_in(command, ["entity_reads", "to_account", "id"], Ecto.UUID.generate())

    assert {:unsupported, "bank_transfer_dependency_authority_mismatch"} =
             BankTransfer.classify(tampered)
  end

  test "requires complete positive cross-currency terms and forbids residual hints on same currency" do
    for {field, reason} <- [
          {"destination_amount", "bank_transfer_destination_amount_invalid"},
          {"exchange_rate", "bank_transfer_exchange_rate_invalid"},
          {"residual_account_id", "bank_transfer_residual_account_id_required"}
        ] do
      assert_raise ArgumentError, reason, fn ->
        BankTransfer.build!(
          Map.put(cross_currency_payload(), field, nil),
          nil,
          runtime_dependencies: dependencies(:create)
        )
      end
    end

    assert_raise ArgumentError, "bank_transfer_residual_type_invalid", fn ->
      BankTransfer.build!(
        Map.put(cross_currency_payload(), "residual_type", "rounding"),
        nil,
        runtime_dependencies: dependencies(:create)
      )
    end

    assert_raise ArgumentError, "bank_transfer_same_currency_residual_forbidden", fn ->
      BankTransfer.build!(
        payload(%{
          "residual_account_id" => @residual_account_id,
          "residual_type" => "fx"
        }),
        nil,
        runtime_dependencies: dependencies(:create)
      )
    end
  end

  test "records approval, void, and delete as one-root lifecycle commands" do
    base = payload()

    approve =
      BankTransfer.build!(
        payload(%{
          "status" => "approved",
          "approved_at" => "2026-07-31T12:00:00Z",
          "approved_by" => "approver@example.com"
        }),
        base,
        semantic_action: :approve,
        runtime_dependencies: dependencies(:update, execution_surface: "not_hook_capable")
      )

    assert approve["codec_version"] == 3
    assert approve["operation"] == "patch"
    assert approve["semantic_action"] == "approve"

    for action <- [:void, :delete] do
      tombstone =
        BankTransfer.build!(payload(%{"status" => "void"}), base,
          semantic_action: action,
          runtime_dependencies: dependencies(:update, execution_surface: "not_hook_capable")
        )

      assert tombstone["codec_version"] == 4
      assert tombstone["operation"] == "tombstone"
      assert tombstone["semantic_action"] == Atom.to_string(action)
    end

    assert_raise ArgumentError, "bank_transfer_physical_destroy_forbidden", fn ->
      BankTransfer.version(:destroy, dependencies(:update))
    end
  end

  test "retry preserves accepted authority and header write sets exclude stable locator identity" do
    base = payload()
    changed = payload(%{"amount" => "125", "destination_amount" => "125"})

    command =
      BankTransfer.build!(changed, base,
        runtime_dependencies: dependencies(:update, entity_reads(changed)),
        input_payload: changed
      )

    retry =
      BankTransfer.retry_command!(
        command["codec_version"],
        command,
        payload(%{"amount" => Decimal.new("125.00"), "destination_amount" => "125.0"})
      )

    assert retry["input_payload"] == command["input_payload"]

    assert BankTransfer.write_set(command, base)["header"] == [
             %{"operation" => "set", "path" => "/amount"},
             %{"operation" => "set", "path" => "/destination_amount"}
           ]
  end

  defp payload(overrides \\ %{}) do
    Map.merge(
      %{
        "id" => nil,
        "source_id" => "transfer-1",
        "source_system" => "api",
        "connection_id" => nil,
        "subsidiary_id" => nil,
        "transfer_number" => nil,
        "amount" => "100",
        "currency" => "USD",
        "destination_amount" => nil,
        "destination_currency" => nil,
        "exchange_rate" => nil,
        "residual_account_id" => nil,
        "residual_type" => nil,
        "transfer_date" => "2026-07-31",
        "memo" => "Treasury transfer",
        "from_account_id" => @from_account_id,
        "from_account_code" => nil,
        "to_account_id" => @to_account_id,
        "to_account_code" => nil,
        "status" => "draft",
        "approved_at" => nil,
        "approved_by" => nil,
        "dimensions" => %{},
        "metadata" => %{}
      },
      overrides
    )
  end

  defp cross_currency_payload(overrides \\ %{}) do
    payload(
      Map.merge(
        %{
          "destination_amount" => "80",
          "destination_currency" => "EUR",
          "exchange_rate" => "0.8",
          "residual_account_id" => @residual_account_id,
          "residual_type" => "fx"
        },
        overrides
      )
    )
  end

  defp dependencies(action_type), do: dependencies(action_type, nil, [])

  defp dependencies(action_type, opts) when is_list(opts),
    do: dependencies(action_type, nil, opts)

  defp dependencies(action_type, entity_reads) when is_map(entity_reads),
    do: dependencies(action_type, entity_reads, [])

  defp dependencies(action_type, entity_reads, opts) do
    selection = %{
      "action_type" => Atom.to_string(action_type),
      "entity_type" => "BankTransfer",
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

    entity_reads =
      entity_reads || entity_reads(payload())

    %{
      "hook_execution" => hook_execution,
      "entity_reads" => entity_reads,
      "dependency_digest" =>
        Digest.component("bank-transfer-dependencies", %{
          "entity_reads" => entity_reads,
          "hook_execution" => hook_execution
        })
    }
  end

  defp account_read(id, reference) do
    %{
      "connection_id" => nil,
      "entity" => "account",
      "id" => id,
      "reference" => reference,
      "source_id" => "#{reference}-account",
      "source_system" => "manual",
      "tenant_id" => @tenant_id
    }
  end

  defp entity_reads(payload) do
    %{
      "from_account" => account_read(@from_account_id, "from"),
      "to_account" => account_read(@to_account_id, "to"),
      "residual_account" => nil,
      "fx" => BankTransfer.fx_evidence(payload),
      "schema_version" => 1
    }
  end
end
