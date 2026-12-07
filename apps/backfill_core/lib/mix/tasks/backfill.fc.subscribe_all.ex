# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Fc.SubscribeAll do
  @moduledoc """
  Subscribes active Stripe Financial Connections accounts to transaction refreshes.

  ## Usage

      mix backfill.fc.subscribe_all
      mix backfill.fc.subscribe_all --api-key sk_test_...
  """

  use Mix.Task
  use Boundary, check: [in: false, out: false]

  import Ecto.Query

  alias Backfill.Repo
  alias Backfill.Resources.Finance.BankAccount
  alias Backfill.Stripe.FinancialConnections.Client
  alias Backfill.Tenants

  @shortdoc "Subscribe active FC accounts to Stripe transaction refreshes"
  @transactions_feature ["transactions"]

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    {opts, _rest} = OptionParser.parse!(args, strict: [api_key: :string])
    api_key = Keyword.get(opts, :api_key) || System.get_env("STRIPE_API_KEY")

    if is_nil(api_key) or api_key == "" do
      raise "Missing Stripe API key. Set STRIPE_API_KEY or pass --api-key."
    end

    accounts = active_fc_accounts()
    Mix.shell().info("Subscribing #{length(accounts)} active FC account(s)...")

    results =
      Enum.map(accounts, fn account ->
        case Client.subscribe_account(account.source_id, @transactions_feature, api_key) do
          {:ok, _stripe_account} ->
            Mix.shell().info("ok #{account.source_id} tenant=#{account.tenant_id}")
            {:ok, account}

          {:error, reason} ->
            Mix.shell().error(
              "failed #{account.source_id} tenant=#{account.tenant_id}: #{inspect(reason)}"
            )

            {:error, account, reason}
        end
      end)

    success_count = Enum.count(results, &match?({:ok, _}, &1))
    failure_count = Enum.count(results, &match?({:error, _, _}, &1))

    Mix.shell().info("Done. subscribed=#{success_count} failed=#{failure_count}")
  end

  defp active_fc_accounts do
    Enum.flat_map(Tenants.list_ids(), fn tenant_id ->
      Repo.with_tenant(tenant_id, fn ->
        from(a in BankAccount,
          where:
            a.tenant_id == ^tenant_id and a.source_system == "stripe_financial_connections" and
              a.status == :active,
          order_by: a.id,
          select: %{tenant_id: a.tenant_id, source_id: a.source_id}
        )
        |> Repo.all()
      end)
    end)
  end
end
