# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Domains.Workflow do
  @moduledoc """
  Domain for workflow execution and processing resources.

  Includes workflow executions, policy runs, and quarantine records.
  """
  use Ash.Domain, otp_app: :backfill_core

  authorization do
    authorize(:when_requested)
  end

  resources do
    resource Backfill.Resources.WorkflowExecution do
      define(:create_workflow_execution, action: :create)
      define(:update_workflow_execution, action: :update)
    end

    resource(Backfill.Resources.QuarantineRecord)

    resource Backfill.Resources.ExecutionManifest do
      define(:create_execution_manifest, action: :create)
      define(:get_execution_manifest_by_hash, action: :by_hash, args: [:composite_hash])
    end

    resource Backfill.Resources.PolicyRun do
      define(:create_policy_run, action: :create)
      define(:record_policy_failure, action: :record_failure)
      define(:run_policy_run, action: :run)
      define(:complete_policy_run, action: :complete)
      define(:fail_policy_run, action: :fail)
      define(:reverse_policy_run, action: :reverse)
      define(:await_reversal_policy_run, action: :await_reversal)
      define(:complete_reversal_policy_run, action: :complete_reversal)
      define(:supersede_policy_run, action: :supersede)
      define(:read_one_policy_run, action: :read, get_by: [:id])
      define(:list_policy_runs, action: :read)
    end
  end
end
