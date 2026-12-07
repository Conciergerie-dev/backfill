# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Provenance.GenericInvoiceDependencies do
  @moduledoc """
  Prints a read-only aggregate preflight for retired generic Invoice dependencies.

      mix backfill.provenance.generic_invoice_dependencies --tenant-id TENANT_UUID

  The output counts configured connections, import rows/jobs, and historical
  quarantine routes without exposing tenant/row IDs, payloads, config, or secrets.
  It never mutates application or Oban state.
  """

  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Provenance.GenericInvoiceDependencyInventory

  @shortdoc "Inventory retired generic Invoice dependencies"

  @impl Mix.Task
  def run(args) do
    {opts, remaining} = OptionParser.parse!(args, strict: [tenant_id: :string])

    if remaining != [] do
      Mix.raise("unexpected arguments: #{Enum.join(remaining, " ")}")
    end

    tenant_id = Keyword.get(opts, :tenant_id) || Mix.raise("--tenant-id is required")
    Mix.Task.run("app.start")

    case GenericInvoiceDependencyInventory.report(tenant_id) do
      {:ok, report} ->
        Mix.shell().info(Jason.encode!(report, pretty: true))

      {:error, :invalid_tenant_id} ->
        Mix.raise("--tenant-id must be a UUID")

      {:error, reason} ->
        Mix.raise("generic Invoice dependency inventory failed: #{inspect(reason)}")
    end
  end
end
