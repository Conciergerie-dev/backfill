# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.ExpenseTest do
  use ExUnit.Case, async: true

  alias Backfill.Inbox.DocumentApproval
  alias Backfill.LedgerCI.CanonicalJSON
  alias Backfill.Provenance.Codecs.Expense
  alias Backfill.Provenance.Digest
  alias Backfill.Provenance.Replayability

  test "source evidence cannot silently downgrade to the two-argument codec contract" do
    assert Expense.version(nil, nil, nil) == Expense.version(nil, nil)

    assert_raise ArgumentError, "expense command source evidence is not supported", fn ->
      Expense.version(nil, nil, %{"kind" => "unexpected"})
    end
  end

  test "builds an exact header and stable-line delta without locator writes" do
    base = %{
      "source_system" => "api",
      "source_id" => "expense-1",
      "connection_id" => "connection-1",
      "amount" => "10.00",
      "description" => "old",
      "transaction_type" => "expense",
      "lines" => [
        %{"line_key" => "line/a", "amount" => "6.00", "expense_account_id" => "account-a"},
        %{"line_key" => "line-b", "amount" => "4.00", "expense_account_id" => "account-b"}
      ]
    }

    current = %{
      "source_system" => "api",
      "source_id" => "expense-1",
      "connection_id" => "connection-1",
      "amount" => "12.00",
      "transaction_type" => "refund",
      "lines" => [
        %{"line_key" => " line/a ", "amount" => "7.00", "expense_account_id" => "account-a"},
        %{"line_key" => "line-c", "amount" => "5.00", "expense_account_id" => "account-c"}
      ]
    }

    command = Expense.build!(current, base)
    write_set = Expense.write_set(command, base)

    assert command["payload"] |> Map.fetch!("lines") |> hd() |> Map.fetch!("line_key") ==
             "line/a"

    assert write_set["header"] == [
             %{"operation" => "set", "path" => "/amount"},
             %{"operation" => "remove", "path" => "/description"},
             %{"operation" => "set", "path" => "/transaction_type"}
           ]

    assert Enum.map(write_set["lines"], &{&1["line_key"], &1["operation"]}) == [
             {"line-b", "remove"},
             {"line-c", "add"},
             {"line/a", "update"}
           ]

    updated = Enum.find(write_set["lines"], &(&1["line_key"] == "line/a"))
    assert updated["paths"] == [%{"operation" => "set", "path" => "/lines/line~1a/amount"}]
    refute Enum.any?(write_set["header"], &(&1["path"] =~ "source"))
    refute Enum.any?(write_set["header"], &(&1["path"] =~ "connection"))
  end

  test "line reordering does not create ordinal-based writes" do
    lines = [
      %{"line_key" => "a", "amount" => "1.00", "expense_account_id" => "account-a"},
      %{"line_key" => "b", "amount" => "2.00", "expense_account_id" => "account-b"}
    ]

    base = %{"source_system" => "api", "source_id" => "expense-1", "lines" => lines}
    current = Map.put(base, "lines", Enum.reverse(lines))
    command = Expense.build!(current, base)

    assert Expense.write_set(command, base)["lines"] == []
    assert Expense.classify(command) == {:replayable, nil}
  end

  test "missing or duplicate stable line identity fails closed" do
    base = %{"source_system" => "api", "source_id" => "expense-1", "lines" => []}

    missing =
      Map.put(base, "lines", [%{"amount" => "1.00", "expense_account_id" => "account-a"}])

    duplicate =
      Map.put(base, "lines", [
        %{"line_key" => "same", "amount" => "1.00", "expense_account_id" => "account-a"},
        %{"line_key" => " same ", "amount" => "2.00", "expense_account_id" => "account-b"}
      ])

    assert Expense.classify(Expense.build!(missing, base)) ==
             {:conflict_required, "expense_line_key_missing"}

    assert Expense.classify(Expense.build!(duplicate, base)) ==
             {:conflict_required, "expense_line_key_duplicate"}
  end

  test "account codes never substitute for account UUIDs" do
    payload = %{
      "source_system" => "api",
      "source_id" => "expense-1",
      "expense_account_code" => "6100",
      "lines" => []
    }

    assert Expense.classify(Expense.build!(payload)) ==
             {:conflict_required, "expense_account_id_required"}
  end

  test "an unstable or unsupported legacy base cannot become replayable" do
    payload = %{
      "source_system" => "api",
      "source_id" => "expense-1",
      "lines" => [%{"line_key" => "line-1", "expense_account_id" => "account-a"}]
    }

    missing_key_base = %{
      "source_system" => "api",
      "source_id" => "expense-1",
      "lines" => [%{"amount" => "1.00", "expense_account_id" => "account-a"}]
    }

    unsupported_base = Map.put(payload, "unregistered_field", true)

    assert Expense.classify(Expense.build!(payload, missing_key_base)) ==
             {:conflict_required, "expense_base_line_key_missing"}

    assert_raise ArgumentError, "expense_base_schema_unsupported", fn ->
      Expense.build!(payload, unsupported_base)
    end
  end

  test "retry identity uses the retained historical command result" do
    input = %{
      "source_system" => "api",
      "source_id" => "expense-1",
      "description" => "before hook",
      "lines" => []
    }

    effective = Map.put(input, "description", "after hook")
    stored = Expense.build!(effective, nil, input_payload: input)

    assert Expense.retry_command!(1, stored, input) == stored

    changed = Expense.retry_command!(1, stored, Map.put(input, "description", "changed input"))
    assert changed["payload"] == effective
    assert changed["input_payload"]["description"] == "changed input"

    assert_raise ArgumentError, "expense command codec version 2 is not retained", fn ->
      Expense.retry_command!(2, stored, input)
    end
  end

  test "semantic delete is explicit, replayable, and retained under its own codec" do
    base = %{
      "source_system" => "api",
      "source_id" => "expense-delete-1",
      "approval_status" => "draft",
      "lines" => []
    }

    deleted = Map.put(base, "approval_status", "void")
    command = Expense.build!(deleted, base, input_payload: deleted, semantic_action: :delete)

    assert command["codec_version"] == 3
    assert command["operation"] == "tombstone"
    assert command["semantic_action"] == "delete"
    assert Expense.classify(command) == {:replayable, nil}
    assert Expense.retry_command!(3, command, deleted) == command
  end

  test "authenticated hook codecs are retained and require read verification" do
    input = %{
      "source_system" => "api",
      "source_id" => "expense-hook-1",
      "description" => "before hook",
      "lines" => []
    }

    effective = Map.put(input, "description", "after hook")
    evidence = hook_evidence()

    command =
      Expense.build!(effective, nil,
        input_payload: input,
        runtime_dependencies: evidence
      )

    assert Expense.retained_versions() == [1, 2, 3, 4, 5, 6, 7]
    assert Expense.replayable_versions() == [1, 4, 5, 6, 7]
    assert Expense.authenticated_versions() == [4, 5, 6, 7]
    assert command["codec_version"] == 4
    assert command["hook_execution"] == evidence

    assert Expense.classify(command) ==
             {:conflict_required, "hook_execution_requires_read_verification"}

    assert Replayability.classify(4, command) ==
             {:conflict_required, "hook_execution_requires_read_verification"}

    assert Expense.read_set(%{"source_id" => "expense-hook-1"}, nil, command)[
             "hook_execution"
           ] == evidence

    retry =
      Expense.retry_command!(
        4,
        command,
        Map.put(input, "description", "different retry input")
      )

    assert retry["payload"] == effective
    assert retry["hook_execution"] == evidence
    assert retry["input_payload"]["description"] == "different retry input"

    tampered =
      put_in(
        evidence,
        ["executions", Access.at(0), "script_digest"],
        String.duplicate("0", 64)
      )

    assert_raise ArgumentError, "hook_execution_evidence_invalid", fn ->
      Expense.build!(effective, nil,
        input_payload: input,
        runtime_dependencies: tampered
      )
    end
  end

  test "document review evidence selects a retained authenticated codec and read binding" do
    input = %{
      "source_system" => "ui",
      "source_id" => "expense-document-review",
      "connection_id" => Ecto.UUID.generate(),
      "expense_account_id" => Ecto.UUID.generate(),
      "payment_account_id" => Ecto.UUID.generate(),
      "vendor_id" => Ecto.UUID.generate(),
      "vendor_name" => "Reviewed Vendor",
      "lines" => [
        %{
          "line_key" => "line-1",
          "amount" => "25.00",
          "expense_account_id" => Ecto.UUID.generate()
        },
        %{
          "line_key" => "line-2",
          "amount" => "5.00",
          "expense_account_id" => Ecto.UUID.generate()
        }
      ]
    }

    evidence = document_review_evidence(input)
    state = evidence["state"]

    writer_binding = %{
      tenant_id: state["tenant_id"],
      group_kind: :ui,
      actor_tenant_id: state["actor"]["tenant_id"],
      actor_id: state["actor"]["user_id"],
      actor_tenant_user_id: state["actor"]["tenant_user_id"],
      actor_role: :accountant,
      actor_membership_status: :accepted,
      idempotency_scope: "document-review:expense:create",
      idempotency_key_digest: state["command_key_digest"],
      correlation_id: evidence["digest"],
      executor_kind: :ui,
      executor_id: "Backfill.Inbox.DocumentApproval/expense/create",
      document_type: "finance.expense",
      event_scope: "document-review:expense:create:expense",
      event_key: "expense-document-review-command",
      group_ordinal: 1,
      expected_base_version_id: nil,
      expected_base_content_hash: nil,
      command_action: :create,
      semantic_action: nil,
      source_evidence_input: input,
      source_evidence_request_identity: %{
        request_id: state["actor"]["request_id"],
        session_digest: state["actor"]["session_digest"]
      },
      target_locator: Expense.target_locator!(input)
    }

    assert DocumentApproval.valid_writer_binding?(evidence, writer_binding)

    refute DocumentApproval.valid_writer_binding?(
             evidence,
             Map.put(writer_binding, :actor_role, :member)
           )

    refute DocumentApproval.valid_writer_binding?(
             evidence,
             put_in(
               writer_binding,
               [:source_evidence_request_identity, :request_id],
               "redirected"
             )
           )

    refute DocumentApproval.valid_writer_binding?(
             evidence,
             Map.put(writer_binding, :actor_tenant_id, Ecto.UUID.generate())
           )

    command =
      Expense.build!(input, nil,
        input_payload: input,
        runtime_dependencies: hook_evidence(),
        source_evidence: evidence
      )

    assert command["codec_version"] == 7
    assert command["source_evidence"] == evidence
    assert Expense.retry_command!(7, command, input)["source_evidence"] == evidence

    assert Expense.read_set(Expense.target_locator!(input), nil, command)["source_evidence"] ==
             evidence

    assert Expense.classify(command) ==
             {:conflict_required, "hook_execution_requires_read_verification"}

    tampered = put_in(evidence, ["state", "document_kind"], "invoice")

    assert_raise ArgumentError, "expense_document_review_evidence_invalid", fn ->
      Expense.build!(input, nil,
        input_payload: input,
        runtime_dependencies: hook_evidence(),
        source_evidence: tampered
      )
    end

    changed_line =
      put_in(input, ["lines", Access.at(0), "expense_account_id"], Ecto.UUID.generate())

    reordered = Map.update!(input, "lines", &Enum.reverse/1)
    changed_line_key = put_in(input, ["lines", Access.at(0), "line_key"], "redirected-line")

    extra_line =
      Map.update!(input, "lines", fn lines ->
        lines ++
          [
            %{
              "line_key" => "extra-line",
              "amount" => "1.00",
              "expense_account_id" => Ecto.UUID.generate()
            }
          ]
      end)

    swapped_headers =
      input
      |> Map.put("expense_account_id", input["payment_account_id"])
      |> Map.put("payment_account_id", input["expense_account_id"])

    changed_vendor =
      input
      |> Map.put("vendor_id", Ecto.UUID.generate())
      |> Map.put("vendor_name", "Redirected Vendor")

    Enum.each(
      [changed_line, reordered, changed_line_key, extra_line, swapped_headers, changed_vendor],
      fn effective ->
        assert_raise ArgumentError, "expense_document_review_evidence_invalid", fn ->
          Expense.build!(effective, nil,
            input_payload: input,
            runtime_dependencies: hook_evidence(),
            source_evidence: evidence
          )
        end
      end
    )

    wrong_digest =
      evidence
      |> put_in(["state", "reviewed_payload_digest"], String.duplicate("0", 64))
      |> put_in(["state", "command", "payload_digest"], String.duplicate("0", 64))
      |> rehash_document_evidence()

    wrong_locator =
      evidence
      |> put_in(["state", "target", "locator", "source_id"], "redirected")
      |> put_in(["state", "command", "target_locator", "source_id"], "redirected")
      |> rehash_document_evidence()

    Enum.each([wrong_digest, wrong_locator], fn invalid ->
      assert_raise ArgumentError, "expense_document_review_evidence_invalid", fn ->
        Expense.build!(input, nil,
          input_payload: input,
          runtime_dependencies: hook_evidence(),
          source_evidence: invalid
        )
      end
    end)
  end

  test "authenticated semantic and tombstone codecs remain conflict-gated" do
    evidence = hook_evidence("update")

    base = %{
      "source_system" => "api",
      "source_id" => "expense-hook-semantic",
      "approval_status" => "draft",
      "lines" => []
    }

    approved = Map.put(base, "approval_status", "approved")

    semantic =
      Expense.build!(approved, base,
        input_payload: approved,
        semantic_action: :approve,
        runtime_dependencies: evidence
      )

    tombstone =
      Expense.build!(Map.put(base, "approval_status", "void"), base,
        input_payload: base,
        semantic_action: :delete,
        runtime_dependencies: evidence
      )

    assert semantic["codec_version"] == 5
    assert tombstone["codec_version"] == 6

    assert Expense.classify(semantic) ==
             {:conflict_required, "hook_execution_requires_read_verification"}

    assert Expense.classify(tombstone) ==
             {:conflict_required, "hook_execution_requires_read_verification"}

    assert Expense.retry_command!(5, semantic, approved)["hook_execution"] == evidence
    assert Expense.retry_command!(6, tombstone, base)["hook_execution"] == evidence
  end

  defp hook_evidence(action_type \\ "create") do
    identity = %{
      "async" => false,
      "compiled_source_digest" => String.duplicate("a", 64),
      "condition_digest" => String.duplicate("b", 64),
      "event" => "before_save",
      "extension_id" => Ecto.UUID.generate(),
      "extension_key" => "expense-codec-test",
      "hook_id" => Ecto.UUID.generate(),
      "mode" => "live",
      "order" => 1,
      "priority" => 100,
      "script_digest" => String.duplicate("c", 64),
      "script_path" => "src/hooks/expense/before-save.ts",
      "version" => 1,
      "version_digest" => String.duplicate("d", 64),
      "version_id" => Ecto.UUID.generate()
    }

    hooks = if action_type == "create", do: [identity], else: []

    selection = %{
      "action_type" => action_type,
      "entity_type" => "Expense",
      "event" => "before_save",
      "execution_surface" =>
        if(action_type == "create", do: "before_save", else: "not_hook_capable"),
      "hooks" => hooks,
      "schema_version" => 1
    }

    execution =
      identity
      |> Map.put("dependencies", [])
      |> Map.put("dependencies_digest", Digest.component("hook-dependencies", []))
      |> Map.put(
        "intercepted_effects_digest",
        Digest.component("hook-intercepted-effects", [])
      )
      |> Map.put("result_digest", String.duplicate("e", 64))
      |> Map.put("status", "ok")

    %{
      "executions" => if(action_type == "create", do: [execution], else: []),
      "schema_version" => 1,
      "selection" => selection,
      "selection_digest" => Digest.component("hook-selection", selection)
    }
  end

  defp document_review_evidence(input) do
    tenant_id = Ecto.UUID.generate()
    task_id = Ecto.UUID.generate()
    upload_id = Ecto.UUID.generate()
    model = "document-review-test-model"
    target = Expense.target_locator!(input)

    line_reads =
      input["lines"]
      |> Enum.with_index()
      |> Enum.map(fn {line, ordinal} ->
        %{
          "ordinal" => ordinal,
          "line_key" => line["line_key"],
          "account_id" => line["expense_account_id"]
        }
      end)

    account_ids =
      ([input["expense_account_id"], input["payment_account_id"]] ++
         Enum.map(line_reads, & &1["account_id"]))
      |> Enum.uniq()
      |> Enum.sort()

    file = %{
      "upload_id" => upload_id,
      "filename" => "receipt.pdf",
      "content_type" => "application/pdf",
      "byte_size" => 100,
      "sha256" => String.duplicate("b", 64),
      "storage_path_digest" => String.duplicate("c", 64)
    }

    extraction = %{
      "schema_version" => 1,
      "model" => model,
      "model_digest" => CanonicalJSON.sha256(%{"model" => model}),
      "schema_digest" => String.duplicate("d", 64),
      "result_digest" => String.duplicate("e", 64)
    }

    state = %{
      "tenant_id" => tenant_id,
      "document_kind" => "expense",
      "task_id" => task_id,
      "task_authority_digest" => String.duplicate("a", 64),
      "upload_id" => upload_id,
      "file" => file,
      "extraction" => extraction,
      "source" => %{
        "task" => %{
          "id" => task_id,
          "tenant_id" => tenant_id,
          "task_type" => "document_review",
          "source_type" => "upload",
          "source_id" => upload_id
        },
        "authority_digest" => String.duplicate("a", 64),
        "file_digest" => CanonicalJSON.sha256(file),
        "extraction_digest" => CanonicalJSON.sha256(extraction)
      },
      "actor" => %{
        "tenant_id" => tenant_id,
        "user_id" => Ecto.UUID.generate(),
        "tenant_user_id" => Ecto.UUID.generate(),
        "membership_role" => "accountant",
        "membership_status" => "accepted",
        "request_id" => "expense-review-request",
        "session_digest" => String.duplicate("f", 64)
      },
      "reviewed_payload_digest" => CanonicalJSON.sha256(input),
      "authoritative_reads" => %{
        "accounts" =>
          Enum.map(
            account_ids,
            &%{"account_id" => &1, "tenant_id" => tenant_id, "active" => true}
          ),
        "account_ids" => account_ids,
        "header_accounts" => %{
          "expense_account_id" => input["expense_account_id"],
          "payment_account_id" => input["payment_account_id"]
        },
        "lines" => line_reads,
        "vendor" => %{
          "lookup" => %{"id" => input["vendor_id"], "name_or_source_id" => nil},
          "record" => %{
            "id" => input["vendor_id"],
            "tenant_id" => tenant_id,
            "name" => input["vendor_name"]
          }
        }
      },
      "target" => %{
        "locator" => target,
        "expected_head" => nil
      },
      "command" => %{
        "resource" => "finance.expense",
        "action" => "create",
        "surface" => "ui",
        "payload_digest" => CanonicalJSON.sha256(input),
        "target_locator" => target,
        "expected_base_version_id" => nil,
        "expected_base_content_hash" => nil
      },
      "command_key_digest" =>
        CanonicalJSON.sha256(%{"command_key" => "expense-document-review-command"})
    }

    %{
      "kind" => "document_review_approval",
      "schema_version" => 1,
      "state" => state,
      "digest" => CanonicalJSON.sha256(%{"document_review_approval" => state})
    }
  end

  defp rehash_document_evidence(evidence) do
    put_in(
      evidence,
      ["digest"],
      CanonicalJSON.sha256(%{"document_review_approval" => evidence["state"]})
    )
  end
end
