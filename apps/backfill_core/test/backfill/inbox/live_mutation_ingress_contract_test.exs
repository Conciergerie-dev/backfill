# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbox.LiveMutationIngressContractTest do
  use ExUnit.Case, async: true

  test "document approvals retain the registered single-root boundary" do
    approval = core_source("inbox/document_approval.ex")
    invoice_codec = core_source("provenance/codecs/invoice.ex")
    expense_codec = core_source("provenance/codecs/expense.ex")
    handlers = app_source("live/inbox/document_review_handlers.ex")

    assert approval =~ "DocumentExtractionEvidence.verify(task, upload)"
    assert approval =~ "DocumentExtractionEvidence.verify_blob(upload, path)"
    assert approval =~ "attach_source_file(tenant.id, kind, upload, blob, result, actor)"
    assert approval =~ "ExpenseWorkflow.process(tenant, workflow_payload, opts)"
    assert approval =~ "InvoiceWorkflow.process(tenant, workflow_payload, opts)"
    assert approval =~ "source_evidence_input: canonical_payload"
    assert approval =~ "source_evidence_request_identity: request_identity"
    assert approval =~ "workflow_tracking?: false"
    assert approval =~ ~s("account_id" => account.id)
    refute approval =~ "account_code"
    refute approval =~ "atomic_companion"

    assert invoice_codec =~ "@authenticated_document_review_version 10"
    assert invoice_codec =~ "DocumentApproval.valid_command_source_evidence?("
    assert expense_codec =~ "@authenticated_document_review_version 7"
    assert expense_codec =~ "DocumentApproval.valid_command_source_evidence?("

    assert handlers =~ "DocumentApproval.approve("
    assert handlers =~ "actor = socket.assigns.actor"
    refute handlers =~ "InvoiceWorkflow"
    refute handlers =~ "ExpenseWorkflow"
  end

  test "policy retry retains exact persisted authority and string worker identity" do
    retry = core_source("inbox/policy_failure_retry.ex")
    worker = core_source("workers/policy_failure_retry_worker.ex")
    engine = core_source("policies/engine.ex")
    actions = app_source("live/inbox/task_actions.ex")

    for required <- [
          "CanonicalMutation",
          "LedgerMutationGroup",
          "policy_input_digest",
          "ExecutionManifests.resolve",
          "Engine.retry_failed_run_exact",
          "evidence_matches_authority?"
        ] do
      assert retry =~ required
    end

    assert worker =~ ~s|%{"tenant_id" => tenant_id} = args|
    assert worker =~ "PolicyFailureRetry.execute(args)"
    refute worker =~ "%{tenant_id:"

    assert engine =~ "def retry_failed_run_exact("
    assert engine =~ "execution_snapshot: resolved"
    assert engine =~ "SnapshotTransaction.assert_active!()"
    assert engine =~ "Transition.run("
    assert retry =~ "Transition.with_document_lock("
    assert retry =~ "SnapshotTransaction.run(fn ->"
    assert retry =~ "release_stripped_code_component"
    assert retry =~ "release_stripped_code_hash"
    refute retry =~ "isolation: :repeatable_read"
    assert actions =~ "PolicyFailureRetry.enqueue("
    refute actions =~ "Engine.run_for_canonical"

    refute retry =~ "PolicyDispatchWorker"
    refute worker =~ "PolicyDispatchWorker"
  end

  defp core_source(path) do
    __DIR__
    |> Path.join("../../../lib/backfill/#{path}")
    |> Path.expand()
    |> File.read!()
  end

  defp app_source(path) do
    __DIR__
    |> Path.join("../../../../backfill_app/lib/backfill_web/#{path}")
    |> Path.expand()
    |> File.read!()
  end
end
