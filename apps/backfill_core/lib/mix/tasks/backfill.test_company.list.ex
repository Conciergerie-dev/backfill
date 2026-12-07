# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.TestCompany.List do
  @moduledoc "Lists scenario packs or scenario-created companies."
  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Testing.Company

  @shortdoc "Lists scenario test companies"

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")
    {opts, _positional} = OptionParser.parse!(args, strict: [json: :boolean, scenarios: :boolean])
    rows = if opts[:scenarios], do: Company.scenarios(), else: Company.list()

    if opts[:json] do
      Mix.shell().info(Jason.encode!(rows, pretty: true))
    else
      Enum.each(rows, &Mix.shell().info(format_row(&1)))
    end
  end

  defp format_row(%{tenant_id: id, name: name, slug: slug}), do: "#{id}  #{slug}  #{name}"
  defp format_row(%{id: id, description: description}), do: "#{id}  #{description}"
end
