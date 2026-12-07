# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Currency.Capability do
  @shortdoc "Plans or applies a data-health-gated tenant currency capability transition"
  @moduledoc """
  Plans an adjacent tenant currency capability transition and applies it only when
  required ledger-health and account-slot gates pass.

      mix backfill.currency.capability --tenant-id TENANT_UUID --to foreign_documents
      mix backfill.currency.capability --tenant-id TENANT_UUID --to foreign_posting --apply
  """

  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Money.CurrencyCapability

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    {opts, _remaining, invalid} =
      OptionParser.parse(args,
        strict: [tenant_id: :string, to: :string, apply: :boolean],
        aliases: [t: :tenant_id]
      )

    tenant_id = opts[:tenant_id]
    target = opts[:to]

    if invalid != [] or not match?({:ok, _}, Ecto.UUID.cast(tenant_id)) or is_nil(target) do
      Mix.raise("expected --tenant-id TENANT_UUID and --to CAPABILITY")
    end

    if opts[:apply] do
      case CurrencyCapability.transition(tenant_id, target) do
        {:ok, tenant} ->
          Mix.shell().info(
            "currency capability updated tenant=#{tenant.id} capability=#{tenant.currency_capability}"
          )

        {:error, reason} ->
          Mix.raise("currency capability transition failed: #{inspect(reason)}")
      end
    else
      case CurrencyCapability.plan(tenant_id, target) do
        {:ok, plan} ->
          Mix.shell().info(
            "currency capability plan tenant=#{tenant_id} from=#{plan.from} to=#{plan.to} " <>
              "direction=#{plan.direction} blockers=#{inspect(plan.blockers)} " <>
              "health=#{inspect(plan.health)}"
          )

        {:error, reason} ->
          Mix.raise("currency capability plan failed: #{inspect(reason)}")
      end
    end
  end
end
