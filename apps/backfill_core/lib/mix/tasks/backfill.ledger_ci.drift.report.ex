# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.LedgerCi.Drift.Report do
  @moduledoc """
  Replays an explicit affected scope and writes a downloadable LedgerCI drift report.

      mix backfill.ledger_ci.drift.report \
        --tenant-id TENANT_UUID \
        --version-ids VERSION_UUID[,VERSION_UUID...] \
        --output tmp/ledgerci-drift.json

  An unexplained-drift alarm is written as an alarm artifact and does not make
  the task fail. Operational failures still fail closed.
  """

  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.LedgerCI.DriftAnalysis

  @shortdoc "Write an in-environment LedgerCI drift report"

  @impl Mix.Task
  def run(args) do
    {opts, _positional} =
      OptionParser.parse!(args,
        strict: [tenant_id: :string, version_ids: :string, output: :string]
      )

    tenant_id = uuid!(Keyword.get(opts, :tenant_id), "--tenant-id")

    version_ids =
      opts
      |> Keyword.get(:version_ids, "")
      |> String.split(",", trim: true)
      |> Enum.map(&uuid!(&1, "--version-ids"))

    if version_ids == [], do: Mix.raise("--version-ids must contain at least one UUID")

    output = Keyword.get(opts, :output, "tmp/ledgerci-drift.json")
    Mix.Task.run("app.start")

    case DriftAnalysis.write_report(tenant_id, version_ids, output) do
      {:ok, artifact} -> Mix.shell().info(Jason.encode!(artifact, pretty: true))
      {:error, reason} -> Mix.raise("LedgerCI drift report failed: #{inspect(reason)}")
    end
  end

  defp uuid!(value, option) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> uuid
      :error -> Mix.raise("#{option} must be a UUID")
    end
  end
end
