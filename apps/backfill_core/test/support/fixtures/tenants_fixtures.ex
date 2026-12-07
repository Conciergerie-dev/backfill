# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.TenantsFixtures do
  @moduledoc false

  import Ecto.Query

  alias Backfill.Domains.Ledger
  alias Backfill.Repo
  alias Backfill.Resources.Tenant
  alias Backfill.Tenants

  @doc """
  Creates a tenant fixture.

  ## Options

    * `:with_default_chart` - When true, creates default accounts with slot
      assignments that match Config.default_account_codes(). This is required
      for tests that run policies which generate journal entries.

  """
  def tenant_fixture(attrs \\ %{}) do
    default_name = "Tenant #{System.unique_integer()}"
    attrs = Enum.into(attrs, %{})
    with_default_chart = Map.get(attrs, :with_default_chart, false)

    attrs =
      attrs
      |> Map.delete(:with_default_chart)
      |> Enum.reduce(%{}, fn {key, value}, acc -> Map.put(acc, to_string(key), value) end)
      |> Map.put_new("name", default_name)

    {:ok, tenant} = Tenants.create_tenant(attrs)

    if with_default_chart do
      create_default_chart(tenant.id)
    end

    tenant
  end

  @doc "Creates a tenant in an unboxed test and removes it and its jobs at test exit."
  def committed_tenant_fixture(attrs \\ %{}) do
    {:ok, tenant} = Repo.transaction(fn -> tenant_fixture(attrs) end)
    ExUnit.Callbacks.on_exit(fn -> delete_committed_tenant!(tenant.id) end)
    tenant
  end

  @doc "Removes a committed tenant fixture and its queued jobs after a multi-connection test."
  def delete_committed_tenant!(tenant_id) do
    Repo.with_tenant(tenant_id, fn ->
      Repo.delete_all(
        from(job in Oban.Job, where: fragment("?->>'tenant_id' = ?", job.args, ^tenant_id))
      )

      {1, nil} = Repo.delete_all(from(tenant in Tenant, where: tenant.id == ^tenant_id))
    end)

    :ok
  end

  @doc """
  Creates a minimal chart of accounts with slot assignments.

  These accounts match the codes in Config.default_account_codes/0 so that
  policy execution can resolve account_ids from account_codes.
  """
  def create_default_chart(tenant_id) do
    accounts = [
      %{code: "1000", name: "Cash", type: "asset", slot: "cash"},
      %{code: "1010", name: "Bank", type: "asset", slot: "bank"},
      %{code: "1050", name: "Stripe Clearing", type: "asset", slot: "stripe_clearing"},
      %{code: "1100", name: "Accounts Receivable", type: "asset", slot: "ar"},
      %{code: "1200", name: "Inventory", type: "asset", slot: "inventory"},
      %{code: "2000", name: "Accounts Payable", type: "liability", slot: "ap"},
      %{code: "2100", name: "Credit Card", type: "liability", slot: "credit_card"},
      %{code: "2200", name: "Tax Payable", type: "liability", slot: "tax"},
      %{code: "3000", name: "Owner's Equity", type: "equity", slot: "owner_equity"},
      %{code: "4000", name: "Revenue", type: "revenue", slot: "revenue"},
      %{code: "4100", name: "Discounts", type: "revenue", slot: "discount"},
      %{code: "4200", name: "Shipping Income", type: "revenue", slot: "shipping_income"},
      %{code: "5000", name: "Expense", type: "expense", slot: "expense"},
      %{code: "5100", name: "Cost of Goods Sold", type: "expense", slot: "cogs"},
      %{code: "5200", name: "Shipping Cost", type: "expense", slot: "shipping_cost"},
      %{code: "5500", name: "Refund Expense", type: "expense", slot: "refund_expense"},
      %{code: "5600", name: "Dispute Expense", type: "expense", slot: "dispute_expense"},
      %{code: "6100", name: "Stripe Fees", type: "expense", slot: "stripe_fees"},
      %{code: "4700", name: "Realized FX Gain", type: "revenue", slot: "realized_fx_gain"},
      %{code: "4710", name: "Unrealized FX Gain", type: "revenue", slot: "unrealized_fx_gain"},
      %{code: "7300", name: "Realized FX Loss", type: "expense", slot: "realized_fx_loss"},
      %{code: "7310", name: "Unrealized FX Loss", type: "expense", slot: "unrealized_fx_loss"}
    ]

    Enum.each(accounts, fn account_attrs ->
      Ledger.create_canonical_account!(
        Map.merge(account_attrs, %{
          tenant_id: tenant_id,
          source_system: "fixture",
          source_id: account_attrs.code,
          active: true
        }),
        tenant: tenant_id
      )
    end)
  end
end
