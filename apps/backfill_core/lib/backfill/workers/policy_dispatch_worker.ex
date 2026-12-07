# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.PolicyDispatchWorker do
  @moduledoc """
  Retired compatibility worker for unauthenticated policy repair jobs.

  Canonical resource writers enqueue `RunPoliciesWorker` while they own the
  canonical mutation. A later scan for versions without policy runs cannot
  recover that authority, so legacy dispatch jobs are discarded without
  reading or mutating canonical or ledger state.
  """

  use Oban.Worker, queue: :policy_dispatch, max_attempts: 1, tags: ["policies"]

  @impl Oban.Worker
  def perform(%Oban.Job{}), do: {:discard, :unauthenticated_policy_dispatch_retired}
end
