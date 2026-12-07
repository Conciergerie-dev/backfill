# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.ReactorComplianceTest do
  @moduledoc """
  Enforces the code-owned GL mutation inventory and workflow boundary.

  The registry owns the canonical resource/action set, ingress dispositions,
  and reviewed direct-writer exceptions. The BF003 harness consumes that same
  registry and scans every application source file for bypasses.
  """
  # Both checks traverse application source, so keep them out of the async pool where
  # full-shard contention can push the BF003 scan past ExUnit's default timeout.
  use ExUnit.Case, async: false

  alias Backfill.Harness.RuleRunner
  alias Backfill.Provenance.GlMutationRegistry

  @repo_root Path.expand("../../../../..", __DIR__)

  test "resource actions, posting behavior, ingress, and direct-writer exceptions are classified" do
    assert :ok = GlMutationRegistry.validate(@repo_root)
  end

  test "application code has no unreviewed direct GL mutation writer" do
    files =
      @repo_root
      |> Path.join("apps/**/*.ex")
      |> Path.wildcard()
      |> Enum.map(&Path.relative_to(&1, @repo_root))
      |> Enum.reject(&String.contains?(&1, "/test/"))

    assert [] = RuleRunner.run(files, repo_root: @repo_root, only: ["BF003"])
  end

  test "Invoice LiveView lifecycle and bulk use only the grouped semantic workflow boundary" do
    path =
      Path.join(
        @repo_root,
        "apps/backfill_app/lib/backfill_web/live/canonical/invoice_live.ex"
      )

    actions_path =
      Path.join(
        @repo_root,
        "apps/backfill_app/lib/backfill_web/live/canonical/invoice_live/actions.ex"
      )

    source = File.read!(path) <> File.read!(actions_path)

    for entrypoint <- ["perform_action", "post", "perform_bulk_action"] do
      assert source =~ "InvoiceWorkflow.#{entrypoint}("
    end

    refute source =~
             ~r/InvoiceWorkflow\.(?:process|submit|approve|reject|void|mark_paid|delete)\(/

    live_view = GlMutationRegistry.fetch_ingress!(:live_view)

    assert live_view.covered_resource_actions.invoice == [
             :create,
             :update,
             :submit,
             :approve,
             :reject,
             :void,
             :mark_paid,
             :delete
           ]
  end
end
