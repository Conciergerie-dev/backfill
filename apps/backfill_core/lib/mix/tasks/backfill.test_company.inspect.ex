# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.TestCompany.Inspect do
  @moduledoc "Inspects a scenario-created company."
  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Testing.Company

  @shortdoc "Inspects a scenario test company"

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    {opts, positional} =
      OptionParser.parse!(args, strict: [json: :boolean, evidence: :string, as_of: :string])

    tenant_id = List.first(positional) || Mix.raise("tenant ID is required")

    inspect_opts =
      [
        evidence_dir: opts[:evidence],
        as_of: parse_date(opts[:as_of])
      ]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    case Company.inspect_company(tenant_id, inspect_opts) do
      {:ok, summary} -> render(summary, opts[:json])
      {:error, reason} -> Mix.raise("unable to inspect company: #{inspect(reason)}")
    end
  end

  defp render(summary, true), do: Mix.shell().info(Jason.encode!(summary, pretty: true))

  defp render(summary, _json?) do
    Mix.shell().info("Tenant: #{summary.tenant_id} (#{summary.slug})")
    Mix.shell().info("Currency: #{summary.functional_currency} / #{summary.currency_capability}")
    Mix.shell().info("Audit: #{summary.audit["status"]}")

    Enum.each(summary.audit["checks"], fn check ->
      Mix.shell().info("  #{check["status"]}  #{check["id"]}  #{check["message"]}")
    end)
  end

  defp parse_date(nil), do: nil

  defp parse_date(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      {:error, _reason} -> Mix.raise("--as-of must use YYYY-MM-DD")
    end
  end
end
