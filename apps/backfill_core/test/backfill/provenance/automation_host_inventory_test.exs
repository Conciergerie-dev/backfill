# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.AutomationHostInventoryTest do
  use ExUnit.Case, async: true

  alias Backfill.Provenance.GlMutationRegistry

  @repo_root Path.expand("../../../../..", __DIR__)

  @retired_hosts [
    %{
      id: :generic_gl_quarantine_replay,
      path: "apps/backfill_core/lib/backfill/quarantine.ex",
      replacement: :original_authenticated_host_retry
    },
    %{
      id: :generic_gl_tombstone,
      path: "apps/backfill_core/lib/backfill/changes/tombstone_after_void.ex",
      replacement: :resource_writer_semantic_tombstone
    },
    %{
      id: :legacy_credit_memo_application,
      path: "apps/backfill_core/lib/backfill/finance/credit_memo_application_service.ex",
      replacement: :credit_memo_atomic_application
    },
    %{
      id: :legacy_vendor_credit_application,
      path: "apps/backfill_core/lib/backfill/finance/vendor_credit_application_service.ex",
      replacement: :vendor_credit_atomic_application
    },
    %{
      id: :unauthenticated_policy_dispatch,
      path: "apps/backfill_core/lib/backfill/workers/policy_dispatch_worker.ex",
      replacement: :writer_owned_policy_dispatch
    }
  ]

  @live_handoffs [
    %{
      id: :hosted_payment_links,
      owner: :stripe_payment_links,
      paths: ["apps/backfill_core/lib/backfill/extensions/payment_links.ex"]
    },
    %{
      id: :document_extraction_approval,
      owner: :extraction_policy_retry,
      paths: [
        "apps/backfill_core/lib/backfill/workers/document_extraction_worker.ex",
        "apps/backfill_app/lib/backfill_web/live/inbox/document_review_handlers.ex"
      ]
    },
    %{
      id: :policy_failure_retry,
      owner: :extraction_policy_retry,
      paths: ["apps/backfill_app/lib/backfill_web/live/inbox/task_actions.ex"]
    },
    %{
      id: :explicit_bank_matching,
      owner: :bank_posting,
      paths: [
        "apps/backfill_core/lib/backfill/matching/invoice_matcher.ex",
        "apps/backfill_core/lib/backfill/matching/bill_matcher.ex"
      ]
    },
    %{
      id: :bank_posting_and_unpost,
      owner: :bank_posting,
      paths: [
        "apps/backfill_core/lib/backfill/inbound/finance/bank_transaction_reactor.ex",
        "apps/backfill_core/lib/backfill/documents/bank_transaction_unposting.ex"
      ]
    },
    %{
      id: :manual_fx_post_and_reversal,
      owner: :manual_fx,
      paths: [
        "apps/backfill_core/lib/backfill/finance/fx_revaluation.ex",
        "apps/backfill_core/lib/backfill/workers/fx_revaluation_reversal_worker.ex",
        "apps/backfill_core/lib/mix/tasks/backfill.fx.revaluation.ex"
      ]
    },
    %{
      id: :deposit_resource_and_trusted_seam,
      owner: :deposit_resource,
      paths: ["apps/backfill_core/lib/backfill/inbound/finance/deposit_workflow.ex"]
    },
    %{
      id: :bank_transfer_resource_and_job_ingest,
      owner: :bank_transfer_resource,
      paths: ["apps/backfill_core/lib/backfill/inbound/finance/bank_transfer_workflow.ex"]
    },
    %{
      id: :manual_journal_and_bank_statement_review,
      owner: :manual_journal_resource,
      paths: ["apps/backfill_app/lib/backfill_web/live/inbox/document_review_handlers.ex"]
    }
  ]

  test "each listed automation host has one owner or a replacement" do
    decisions =
      Enum.map(@retired_hosts, &{&1.id, :retired}) ++
        Enum.map(@live_handoffs, &{&1.id, {:covered_by, &1.owner}})

    assert length(decisions) == length(Enum.uniq_by(decisions, &elem(&1, 0)))
    assert Enum.all?(@retired_hosts, &(&1.replacement != nil))

    for %{path: path} <- @retired_hosts do
      assert File.regular?(Path.join(@repo_root, path)), "missing retired host #{path}"
    end

    for %{paths: paths} <- @live_handoffs, path <- paths do
      assert File.regular?(Path.join(@repo_root, path)), "missing delegated host #{path}"
    end
  end

  test "active handlers cover payments, document review, policy retries, bank posting, and FX" do
    payment_links = source("apps/backfill_core/lib/backfill/extensions/payment_links/webhook.ex")
    assert payment_links =~ ~s("checkout.session.completed")
    assert payment_links =~ ~s("checkout.session.expired")

    document_review =
      source("apps/backfill_app/lib/backfill_web/live/inbox/document_review_handlers.ex")

    assert document_review =~ ~s(handle_approve(%{"action" => "create_invoice"})
    assert document_review =~ ~s(handle_approve(%{"action" => "create_expense"})
    assert document_review =~ ~s(handle_approve(%{"action" => "import_transactions"})

    task_actions = source("apps/backfill_app/lib/backfill_web/live/inbox/task_actions.ex")
    assert task_actions =~ "handle_retry_policy_run"

    bank_accounts = source("apps/backfill_app/lib/backfill_web/live/bank_accounts_live.ex")
    assert bank_accounts =~ ~s(handle_event("quick_post")
    assert bank_accounts =~ ~s(handle_event("bulk_post")
    assert bank_accounts =~ ~s(handle_event("bulk_unpost")

    fx_task = source("apps/backfill_core/lib/mix/tasks/backfill.fx.revaluation.ex")
    assert fx_task =~ "FxRevaluation.post"
  end

  test "retired compatibility hosts contain no mutation fallback" do
    quarantine = source("apps/backfill_core/lib/backfill/quarantine.ex")
    assert quarantine =~ ":gl_mutation_replay_retired"

    tombstone = source("apps/backfill_core/lib/backfill/changes/tombstone_after_void.ex")
    assert tombstone =~ ":authenticated_gl_tombstone_context_required"

    credit_application =
      source("apps/backfill_core/lib/backfill/finance/credit_memo_application_service.ex")

    assert credit_application =~ ":legacy_credit_memo_application_retired"
    refute credit_application =~ "Ash.update"
    refute credit_application =~ "DocumentGraph.create_edge"

    vendor_application =
      source("apps/backfill_core/lib/backfill/finance/vendor_credit_application_service.ex")

    assert vendor_application =~ ":legacy_vendor_credit_application_retired"
    refute vendor_application =~ "Ash.update"
    refute vendor_application =~ "DocumentGraph.create_edge"

    policy_dispatch = source("apps/backfill_core/lib/backfill/workers/policy_dispatch_worker.ex")
    assert policy_dispatch =~ ":unauthenticated_policy_dispatch_retired"
    refute policy_dispatch =~ "Backfill.Repo"
    refute policy_dispatch =~ "RunPoliciesWorker.enqueue"
    refute policy_dispatch =~ "CanonicalVersion"
  end

  test "generic tombstone callers cannot widen silently" do
    tombstone_callers =
      production_sources()
      |> Enum.filter(fn {_path, contents} ->
        String.contains?(contents, "Tombstone.create_and_reverse(")
      end)
      |> Enum.map(&elem(&1, 0))
      |> Enum.sort()

    assert tombstone_callers == [
             "apps/backfill_core/lib/backfill/changes/tombstone_after_void.ex",
             "apps/backfill_core/lib/backfill/testing/step_adapter.ex"
           ]
  end

  test "dead application and policy mutators have no production caller" do
    sources = production_sources()

    refute Enum.any?(sources, fn {path, contents} ->
             path != "apps/backfill_core/lib/backfill/finance/credit_memo_application_service.ex" and
               Regex.match?(
                 ~r/CreditMemoApplicationService\.(apply_credit|unapply_credit)\(/,
                 contents
               )
           end)

    refute Enum.any?(sources, fn {path, contents} ->
             path !=
               "apps/backfill_core/lib/backfill/finance/vendor_credit_application_service.ex" and
               Regex.match?(
                 ~r/VendorCreditApplicationService\.(apply_credit|unapply_credit)\(/,
                 contents
               )
           end)

    refute Enum.any?(sources, fn {path, contents} ->
             path != "apps/backfill_core/lib/backfill/workers/policy_dispatch_worker.ex" and
               String.contains?(contents, "PolicyDispatchWorker")
           end)
  end

  test "the shared mutation inventory reports no unclassified production host" do
    assert :ok = GlMutationRegistry.validate(@repo_root)
  end

  defp production_sources do
    [
      "apps/backfill_core/lib/**/*.ex",
      "apps/backfill_app/lib/**/*.ex"
    ]
    |> Enum.flat_map(&Path.wildcard(Path.join(@repo_root, &1)))
    |> Enum.map(fn path -> {Path.relative_to(path, @repo_root), File.read!(path)} end)
  end

  defp source(path), do: File.read!(Path.join(@repo_root, path))
end
