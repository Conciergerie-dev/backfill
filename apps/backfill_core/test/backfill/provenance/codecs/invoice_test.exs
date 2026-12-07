# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.InvoiceTest do
  use ExUnit.Case, async: true

  alias Backfill.LedgerCI.CanonicalJSON
  alias Backfill.Provenance.Codecs.Invoice
  alias Backfill.Provenance.Digest
  alias Backfill.Provenance.Replayability

  test "builds header and stable-line writes without treating locators as mutable content" do
    base =
      payload([
        %{"line_key" => "line/a", "amount" => "60.00", "account_id" => "account-a"},
        %{"line_key" => "line-b", "amount" => "40.00", "account_id" => "account-b"}
      ])

    current =
      base
      |> Map.put("total_amount", "125.00")
      |> Map.put("source_id", "attempted-retarget")
      |> Map.put("lines", [
        %{
          "line_key" => " line/a ",
          "amount" => "75.00",
          "account_id" => "account-a",
          "amount_includes_tax" => false
        },
        %{"line_key" => "line-c", "amount" => "50.00", "account_id" => "account-c"}
      ])

    command = Invoice.build!(current, base)
    write_set = Invoice.write_set(command, base)

    assert command["payload"] |> Map.fetch!("lines") |> hd() |> Map.fetch!("line_key") ==
             "line/a"

    assert command["payload"]["lines"] |> hd() |> Map.fetch!("amount_includes_tax") == false

    assert write_set["header"] == [%{"operation" => "set", "path" => "/total_amount"}]

    assert Enum.map(write_set["lines"], &{&1["line_key"], &1["operation"]}) == [
             {"line-b", "remove"},
             {"line-c", "add"},
             {"line/a", "update"}
           ]

    refute Enum.any?(write_set["header"], &(&1["path"] =~ "source"))
    refute Enum.any?(write_set["header"], &(&1["path"] =~ "connection"))
  end

  test "line order alone is not identity, but persisted line_number remains content" do
    lines = [
      %{"line_key" => "a", "line_number" => 1, "amount" => "40.00"},
      %{"line_key" => "b", "line_number" => 2, "amount" => "60.00"}
    ]

    base = payload(lines)
    reordered = Map.put(base, "lines", Enum.reverse(lines))

    assert reordered |> Invoice.build!(base) |> Invoice.write_set(base) |> Map.fetch!("lines") ==
             []

    renumbered =
      Map.put(base, "lines", [
        %{"line_key" => "a", "line_number" => 2, "amount" => "40.00"},
        %{"line_key" => "b", "line_number" => 1, "amount" => "60.00"}
      ])

    assert Enum.map(Invoice.write_set(Invoice.build!(renumbered, base), base)["lines"], fn line ->
             {line["line_key"], line["operation"]}
           end) == [{"a", "update"}, {"b", "update"}]
  end

  test "provider line_ref is promoted while UI ordinals and ambiguous lines fail closed" do
    base = payload([])

    promoted =
      payload([
        %{
          "line_key" => "line_0",
          "line_ref" => "provider-line-42",
          "amount" => "100.00"
        }
      ])

    assert Invoice.build!(promoted, base)["payload"]["lines"]
           |> hd()
           |> Map.fetch!("line_key") == "provider-line-42"

    unstable = payload([%{"line_key" => "line_0", "amount" => "100.00"}])
    missing = payload([%{"amount" => "100.00"}])

    duplicate =
      payload([
        %{"line_key" => "same", "amount" => "40.00"},
        %{"line_key" => " same ", "amount" => "60.00"}
      ])

    assert_raise ArgumentError, "invoice_line_key_unstable", fn ->
      Invoice.build!(unstable, base)
    end

    assert_raise ArgumentError, "invoice_line_key_missing", fn ->
      Invoice.build!(missing, base)
    end

    assert_raise ArgumentError, "invoice_line_key_duplicate", fn ->
      Invoice.build!(duplicate, base)
    end
  end

  test "account codes never substitute for account UUIDs" do
    invalid = payload([%{"line_key" => "line-1", "account_code" => "4000", "amount" => "100"}])

    assert_raise ArgumentError, "invoice_account_id_required", fn ->
      Invoice.build!(invalid)
    end

    valid =
      payload([
        %{
          "line_key" => "line-1",
          "account_id" => Ecto.UUID.generate(),
          "account_code" => nil,
          "amount" => "100"
        }
      ])

    assert Invoice.classify(Invoice.build!(valid)) == {:replayable, nil}
  end

  test "semantic lifecycle commands retain their distinct action and tombstone boundary" do
    base = payload([%{"line_key" => "line-1", "amount" => "100.00"}])

    for action <- [:submit, :approve, :reject, :void, :mark_paid, :update_balance] do
      command =
        Invoice.build!(base, base,
          input_payload: base,
          semantic_action: action
        )

      assert command["codec_version"] == 2
      assert command["operation"] == "replace"
      assert command["semantic_action"] == Atom.to_string(action)
      assert Invoice.classify(command) == {:replayable, nil}
    end

    delete =
      Invoice.build!(Map.put(base, "approval_status", "void"), base,
        input_payload: base,
        semantic_action: :delete
      )

    assert delete["codec_version"] == 3
    assert delete["operation"] == "tombstone"
    assert delete["semantic_action"] == "delete"
    assert Invoice.classify(delete) == {:replayable, nil}
  end

  test "authenticated hook output is retained, read-bound, and tamper rejected" do
    input = payload([%{"line_key" => "line-1", "amount" => "100.00"}])
    effective = Map.put(input, "document_number", "HOOK-ACCEPTED")
    evidence = hook_evidence()

    command =
      Invoice.build!(effective, nil,
        input_payload: input,
        runtime_dependencies: evidence
      )

    assert Invoice.retained_versions() == [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
    assert Invoice.replayable_versions() == [1, 4, 5, 6, 7, 8, 9, 10]
    assert Invoice.authenticated_versions() == [4, 5, 6, 7, 8, 9, 10]
    assert command["codec_version"] == 4
    assert command["hook_execution"] == evidence

    assert Invoice.classify(command) ==
             {:conflict_required, "hook_execution_requires_read_verification"}

    assert Replayability.classify(4, command) ==
             {:conflict_required, "hook_execution_requires_read_verification"}

    assert Invoice.read_set(Invoice.target_locator!(input), nil, command)["hook_execution"] ==
             evidence

    retry =
      Invoice.retry_command!(
        4,
        command,
        Map.put(input, "document_number", "different retry input")
      )

    assert retry["payload"] == effective
    assert retry["hook_execution"] == evidence
    assert retry["input_payload"]["document_number"] == "different retry input"

    tampered =
      put_in(
        evidence,
        ["executions", Access.at(0), "script_digest"],
        String.duplicate("0", 64)
      )

    assert_raise ArgumentError, "hook_execution_evidence_invalid", fn ->
      Invoice.build!(effective, nil,
        input_payload: input,
        runtime_dependencies: tampered
      )
    end
  end

  test "document review evidence selects a retained authenticated codec and read binding" do
    input =
      payload([
        %{
          "line_key" => "line-1",
          "amount" => "100.00",
          "account_id" => Ecto.UUID.generate()
        },
        %{
          "line_key" => "line-2",
          "amount" => "20.00",
          "account_id" => Ecto.UUID.generate()
        }
      ])
      |> Map.put("source_system", "ui")
      |> Map.put("customer_id", Ecto.UUID.generate())
      |> Map.put("customer_name", "Reviewed Customer")

    evidence = document_review_evidence(input)

    command =
      Invoice.build!(input, nil,
        input_payload: input,
        runtime_dependencies: hook_evidence(),
        source_evidence: evidence
      )

    assert command["codec_version"] == 10
    assert command["source_evidence"] == evidence
    assert Invoice.retry_command!(10, command, input)["source_evidence"] == evidence

    assert Invoice.read_set(Invoice.target_locator!(input), nil, command)["source_evidence"] ==
             evidence

    assert Invoice.classify(command) ==
             {:conflict_required, "hook_execution_requires_read_verification"}

    tampered = put_in(evidence, ["state", "document_kind"], "expense")

    assert_raise ArgumentError, "invoice_document_review_evidence_invalid", fn ->
      Invoice.build!(input, nil,
        input_payload: input,
        runtime_dependencies: hook_evidence(),
        source_evidence: tampered
      )
    end

    changed_line = put_in(input, ["lines", Access.at(0), "account_id"], Ecto.UUID.generate())
    reordered = Map.update!(input, "lines", &Enum.reverse/1)
    changed_line_key = put_in(input, ["lines", Access.at(0), "line_key"], "redirected-line")

    extra_line =
      Map.update!(input, "lines", fn lines ->
        lines ++
          [
            %{
              "line_key" => "extra-line",
              "amount" => "1.00",
              "account_id" => Ecto.UUID.generate()
            }
          ]
      end)

    changed_customer =
      input
      |> Map.put("customer_id", Ecto.UUID.generate())
      |> Map.put("customer_name", "Redirected Customer")

    Enum.each(
      [changed_line, reordered, changed_line_key, extra_line, changed_customer],
      fn effective ->
        assert_raise ArgumentError, "invoice_document_review_evidence_invalid", fn ->
          Invoice.build!(effective, nil,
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
      assert_raise ArgumentError, "invoice_document_review_evidence_invalid", fn ->
        Invoice.build!(input, nil,
          input_payload: input,
          runtime_dependencies: hook_evidence(),
          source_evidence: invalid
        )
      end
    end)
  end

  test "recurring commands bind canonical template evidence into command and read set" do
    input = payload([%{"line_key" => "line-1", "amount" => "100.00"}])
    hook_evidence = hook_evidence()

    state = %{
      "entity_type" => "invoice",
      "scheduled_at" => "2026-07-23T12:00:00.000000Z",
      "template_id" => Ecto.UUID.generate(),
      "tenant_id" => Ecto.UUID.generate()
    }

    source_evidence = %{
      "digest" => Digest.component("recurring-invoice-template-state", state),
      "digest_codec_version" => 1,
      "kind" => "recurring_invoice_template",
      "schema_version" => 1,
      "state" => state
    }

    command =
      Invoice.build!(input, nil,
        input_payload: input,
        runtime_dependencies: hook_evidence,
        source_evidence: source_evidence
      )

    assert command["codec_version"] == 8
    assert command["source_evidence"] == source_evidence

    assert Invoice.read_set(Invoice.target_locator!(input), nil, command)["source_evidence"] ==
             source_evidence

    tampered = put_in(source_evidence, ["state", "entity_type"], "vendor_bill")

    assert_raise ArgumentError, "recurring_invoice_source_evidence_invalid", fn ->
      Invoice.build!(input, nil,
        input_payload: input,
        runtime_dependencies: hook_evidence,
        source_evidence: tampered
      )
    end
  end

  defp document_review_evidence(input) do
    tenant_id = Ecto.UUID.generate()
    task_id = Ecto.UUID.generate()
    upload_id = Ecto.UUID.generate()
    model = "document-review-test-model"
    target = Invoice.target_locator!(input)

    line_reads =
      input["lines"]
      |> Enum.with_index()
      |> Enum.map(fn {line, ordinal} ->
        %{
          "ordinal" => ordinal,
          "line_key" => line["line_key"],
          "account_id" => line["account_id"]
        }
      end)

    account_ids = line_reads |> Enum.map(& &1["account_id"]) |> Enum.uniq() |> Enum.sort()

    file = %{
      "upload_id" => upload_id,
      "filename" => "invoice.pdf",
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
      "document_kind" => "invoice",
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
        "request_id" => "invoice-review-request",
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
        "header_accounts" => %{},
        "lines" => line_reads,
        "customer" => %{
          "lookup" => %{"id" => input["customer_id"], "name_or_source_id" => nil},
          "record" => %{
            "id" => input["customer_id"],
            "tenant_id" => tenant_id,
            "name" => input["customer_name"]
          }
        }
      },
      "target" => %{
        "locator" => target,
        "expected_head" => nil
      },
      "command" => %{
        "resource" => "finance.invoice",
        "action" => "create",
        "surface" => "ui",
        "payload_digest" => CanonicalJSON.sha256(input),
        "target_locator" => target,
        "expected_base_version_id" => nil,
        "expected_base_content_hash" => nil
      },
      "command_key_digest" => String.duplicate("2", 64)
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

  test "opening commands retain and revalidate exact source evidence" do
    input = payload([%{"line_key" => "opening-balance-equity", "amount" => "100.00"}])
    evidence = opening_evidence()

    command =
      Invoice.build!(input, nil,
        input_payload: input,
        runtime_dependencies: hook_evidence(),
        source_evidence: evidence
      )

    assert command["codec_version"] == 9
    assert command["source_evidence"] == evidence
    assert Invoice.retry_command!(9, command, input)["source_evidence"] == evidence

    assert Invoice.read_set(Invoice.target_locator!(input), nil, command)["source_evidence"] ==
             evidence

    tampered = put_in(evidence, ["state", "source_command", "command_id"], "forged")

    assert_raise ArgumentError, "opening_balance_source_evidence_invalid", fn ->
      Invoice.build!(input, nil,
        input_payload: input,
        runtime_dependencies: hook_evidence(),
        source_evidence: tampered
      )
    end
  end

  test "authenticated updates retain before-save hook evidence in their own version" do
    base = payload([%{"line_key" => "line-1", "amount" => "100.00"}])
    effective = Map.put(base, "document_number", "HOOK-UPDATED")
    evidence = hook_evidence("update", "before_save")

    command =
      Invoice.build!(effective, base,
        input_payload: base,
        runtime_dependencies: evidence
      )

    assert command["codec_version"] == 7
    assert command["hook_execution"] == evidence

    assert Invoice.classify(command) ==
             {:conflict_required, "hook_execution_requires_read_verification"}

    assert Replayability.classify(7, command) ==
             {:conflict_required, "hook_execution_requires_read_verification"}
  end

  test "semantic actions are explicitly labeled not hook capable" do
    base = payload([%{"line_key" => "line-1", "amount" => "100.00"}])
    evidence = hook_evidence("update")

    command =
      Invoice.build!(Map.put(base, "approval_status", "approved"), base,
        input_payload: base,
        semantic_action: :approve,
        runtime_dependencies: evidence
      )

    assert command["codec_version"] == 5

    assert get_in(command, ["hook_execution", "selection", "execution_surface"]) ==
             "not_hook_capable"

    assert Invoice.classify(command) ==
             {:conflict_required, "hook_execution_requires_read_verification"}
  end

  defp payload(lines) do
    %{
      "connection_id" => Ecto.UUID.generate(),
      "source_system" => "api",
      "source_id" => "invoice-1",
      "currency" => "USD",
      "total_amount" => "100.00",
      "document_date" => "2026-07-23",
      "lines" => lines
    }
  end

  defp hook_evidence(action_type \\ "create", execution_surface \\ nil) do
    identity = %{
      "async" => false,
      "compiled_source_digest" => String.duplicate("a", 64),
      "condition_digest" => String.duplicate("b", 64),
      "event" => "before_save",
      "extension_id" => Ecto.UUID.generate(),
      "extension_key" => "invoice-codec-test",
      "hook_id" => Ecto.UUID.generate(),
      "mode" => "live",
      "order" => 1,
      "priority" => 100,
      "script_digest" => String.duplicate("c", 64),
      "script_path" => "src/hooks/invoice/before-save.ts",
      "version" => 1,
      "version_digest" => String.duplicate("d", 64),
      "version_id" => Ecto.UUID.generate()
    }

    execution_surface =
      execution_surface ||
        if(action_type == "create", do: "before_save", else: "not_hook_capable")

    hooks = if execution_surface == "before_save", do: [identity], else: []

    selection = %{
      "action_type" => action_type,
      "entity_type" => "Invoice",
      "event" => "before_save",
      "execution_surface" => execution_surface,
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
      "executions" => if(execution_surface == "before_save", do: [execution], else: []),
      "schema_version" => 1,
      "selection" => selection,
      "selection_digest" => Digest.component("hook-selection", selection)
    }
  end

  defp opening_evidence do
    tenant_id = "20000000-0000-0000-0000-000000000001"
    customer_id = "30000000-0000-0000-0000-000000000001"
    account_id = "10000000-0000-0000-0000-000000000001"
    source_id = "customer-source"
    as_of_date = "2026-07-23"

    state = %{
      "amount" => "100",
      "as_of_date" => as_of_date,
      "currency" => "USD",
      "entity" => %{
        "entity_id" => customer_id,
        "entity_type" => "customer",
        "inserted_at" => "2026-07-23T01:02:03.000000Z",
        "source_id" => source_id,
        "source_system" => "manual",
        "tenant_id" => tenant_id
      },
      "opening_balance_account" => %{
        "account_id" => account_id,
        "active" => true,
        "slot" => "opening_balance_equity",
        "tenant_id" => tenant_id,
        "type" => "equity"
      },
      "resource" => "invoice",
      "source_command" => %{
        "command_id" =>
          "opening-balance-command:" <>
            Digest.component("opening-balance-source-command", %{
              "amount" => "100",
              "as_of_date" => as_of_date,
              "currency" => "USD",
              "entity_id" => customer_id,
              "entity_type" => "customer",
              "resource" => "invoice",
              "source_id" => source_id,
              "source_system" => "manual"
            }),
        "command_type" => "customer_create",
        "schema_version" => 1
      },
      "source_locator" => %{
        "source_id" => "opening-balance:customer:#{customer_id}:#{as_of_date}",
        "source_system" => "opening_balance"
      },
      "stable_line_id" => "opening-balance-equity",
      "tenant_id" => tenant_id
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
