# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.TestCompany.Destroy do
  @moduledoc "Destroys a scenario-created company through the tenant resource."
  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Testing.Company

  @shortdoc "Destroys a scenario test company"

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")
    {opts, positional} = OptionParser.parse!(args, strict: [json: :boolean])
    tenant_id = List.first(positional) || Mix.raise("tenant ID is required")

    case Company.destroy(tenant_id) do
      :ok ->
        message =
          if opts[:json],
            do: Jason.encode!(%{tenant_id: tenant_id, destroyed: true}),
            else: "Destroyed #{tenant_id}"

        Mix.shell().info(message)

      {:error, reason} ->
        Mix.raise("unable to destroy company: #{inspect(reason)}")
    end
  end
end
