# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Provenance.RecurringTemplateJobs do
  @moduledoc """
  Prints a read-only aggregate preflight for recurring-template jobs.

      mix backfill.provenance.recurring_template_jobs --tenant-id TENANT_UUID

  The output classifies authenticated-v1 Invoice, blocking pre-v1 Invoice,
  retained VendorBill, malformed/orphaned, and terminal historical work without
  exposing tenant/job/template IDs, payloads, digests, or scheduled timestamps.
  It never mutates the Oban queue.
  """

  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Provenance.RecurringTemplateJobInventory

  @shortdoc "Inventory recurring-template job mutation provenance"

  @impl Mix.Task
  def run(args) do
    {opts, remaining} = OptionParser.parse!(args, strict: [tenant_id: :string])

    if remaining != [] do
      Mix.raise("unexpected arguments: #{Enum.join(remaining, " ")}")
    end

    tenant_id = Keyword.get(opts, :tenant_id) || Mix.raise("--tenant-id is required")
    Mix.Task.run("app.start")

    case RecurringTemplateJobInventory.report(tenant_id) do
      {:ok, report} ->
        Mix.shell().info(Jason.encode!(report, pretty: true))

      {:error, :invalid_tenant_id} ->
        Mix.raise("--tenant-id must be a UUID")

      {:error, reason} ->
        Mix.raise("recurring-template job inventory failed: #{inspect(reason)}")
    end
  end
end
