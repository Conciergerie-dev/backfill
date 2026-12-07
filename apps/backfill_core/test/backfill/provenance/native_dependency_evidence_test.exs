# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.NativeDependencyEvidenceTest do
  use ExUnit.Case, async: true

  alias Backfill.Provenance.{Digest, HookExecutionEvidence, NativeDependencyEvidence}

  test "native policy is explicit, digest-bound, and valid for existing authenticated codecs" do
    for surface <- [:before_save, :not_hook_capable] do
      assert {:ok, evidence} =
               NativeDependencyEvidence.attest("Invoice", :update, execution_surface: surface)

      assert evidence["selection"]["selection_policy"] == "native_only"
      assert evidence["selection"]["hooks"] == []
      assert HookExecutionEvidence.valid_evidence?(evidence)

      refute HookExecutionEvidence.valid_evidence?(
               put_in(evidence, ["selection", "selection_policy"], "altered")
             )
    end
  end

  test "historical execution evidence still validates and detects changed source or effects" do
    identity = %{
      "async" => false,
      "event" => "before_save",
      "mode" => "live",
      "order" => 1,
      "priority" => 100,
      "version" => 1,
      "extension_key" => "historical",
      "script_path" => "src/hooks/invoice/before-save.ts",
      "extension_id" => "8ab8c2c8-53e0-4caf-94bd-d1c04b14f8f2",
      "hook_id" => "647c6946-9969-4816-8666-7e6c5720964b",
      "version_id" => "39f58aaf-91bd-439c-882c-e8410f3089b1",
      "compiled_source_digest" => String.duplicate("a", 64),
      "condition_digest" => String.duplicate("b", 64),
      "script_digest" => String.duplicate("c", 64),
      "version_digest" => String.duplicate("d", 64)
    }

    selection = %{
      "action_type" => "create",
      "entity_type" => "Invoice",
      "event" => "before_save",
      "execution_surface" => "before_save",
      "hooks" => [identity],
      "schema_version" => 1
    }

    execution =
      Map.merge(identity, %{
        "dependencies" => [],
        "dependencies_digest" => Digest.component("hook-dependencies", []),
        "intercepted_effects_digest" => Digest.component("hook-intercepted-effects", []),
        "result_digest" => String.duplicate("e", 64),
        "status" => "ok"
      })

    evidence = %{
      "schema_version" => 1,
      "selection" => selection,
      "executions" => [execution],
      "selection_digest" => Digest.component("hook-selection", selection)
    }

    assert HookExecutionEvidence.valid_evidence?(evidence)

    refute HookExecutionEvidence.valid_evidence?(
             put_in(
               evidence,
               ["executions", Access.at(0), "script_digest"],
               String.duplicate("f", 64)
             )
           )

    refute HookExecutionEvidence.valid_evidence?(
             put_in(
               evidence,
               ["executions", Access.at(0), "intercepted_effects_digest"],
               String.duplicate("f", 64)
             )
           )

    refute HookExecutionEvidence.valid_evidence?(Map.put(evidence, "executions", []))
  end
end
