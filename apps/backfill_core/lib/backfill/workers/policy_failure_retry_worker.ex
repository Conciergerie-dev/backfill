# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.PolicyFailureRetryWorker do
  @moduledoc """
  Executes one actor-authenticated inbox retry against an exact failed policy run.
  """

  use Oban.Worker,
    queue: :policy_dispatch,
    max_attempts: 5,
    tags: ["policy_failure_retry"],
    unique: [
      period: :infinity,
      fields: [:worker, :args],
      keys: [
        :schema_version,
        :tenant_id,
        :task_id,
        :policy_run_id,
        :canonical_version_id,
        :mutation_id,
        :mutation_group_id,
        :policy_id,
        :evidence_digest
      ]
    ]

  alias Backfill.Inbox.PolicyFailureRetry

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"tenant_id" => tenant_id} = args}) do
    Backfill.TenantContext.with(tenant_id, fn ->
      PolicyFailureRetry.execute(args)
    end)
  end
end
