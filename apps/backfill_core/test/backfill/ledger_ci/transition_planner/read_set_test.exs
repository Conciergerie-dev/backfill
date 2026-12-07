# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.TransitionPlanner.ReadSetTest do
  use ExUnit.Case, async: true

  alias Backfill.LedgerCI.TransitionPlanner.ReadSet

  test "records policy scheduling metadata in the semantic dependency boundary" do
    bundle = %{
      policy_meta: %{
        id: "40000000-0000-0000-0000-000000000001",
        module: Backfill.Policies.InvoicePack,
        priority: 17,
        exclusive: true
      },
      manifest: %{
        schema_version: 1,
        composite_hash: "manifest",
        config_hash: "config",
        code_hash: "code",
        clock_hash: "clock",
        config_component: %{},
        code_component: %{
          policy_module: %{
            name: "Backfill.Policies.InvoicePack",
            digest: "policy-digest"
          }
        }
      }
    }

    read_set = ReadSet.build([], [bundle], [], [])

    assert read_set["policies"] == [
             %{
               "exclusive" => true,
               "id" => "40000000-0000-0000-0000-000000000001",
               "module" => "Backfill.Policies.InvoicePack",
               "module_digest" => "policy-digest",
               "priority" => 17
             }
           ]

    changed = put_in(bundle, [:policy_meta, :priority], 18)

    refute ReadSet.fingerprint(read_set) ==
             ReadSet.fingerprint(ReadSet.build([], [changed], [], []))
  end
end
