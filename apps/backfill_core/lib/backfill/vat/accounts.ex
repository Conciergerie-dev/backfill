# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Vat.Accounts do
  @moduledoc """
  Fork: the VAT accounts of the French chart, created when first needed. An existing account with
  the exact code and name is reused; one with the code under another name is never touched.
  """

  require Ash.Query

  alias Backfill.Domains.Ledger
  alias Backfill.Resources.Finance.Account

  @accounts %{
    "tax_recoverable" => %{
      code: "44566",
      name: "TVA déductible sur autres biens et services",
      type: "asset",
      sub_type: "other_current_asset"
    },
    "tax" => %{
      code: "44571",
      name: "TVA collectée",
      type: "liability",
      sub_type: "other_current_liability"
    }
  }

  @spec ensure(String.t(), String.t(), Backfill.Actor.t()) ::
          {:ok, Account.t()} | {:error, {:vat_account_conflict, String.t()}} | {:error, term()}
  def ensure(tenant_id, slot, actor) when is_map_key(@accounts, slot) do
    spec = Map.fetch!(@accounts, slot)

    case active_account(tenant_id, slot: slot) do
      %Account{} = account -> {:ok, account}
      nil -> reuse_or_create(tenant_id, slot, spec, actor)
    end
  end

  defp reuse_or_create(tenant_id, slot, spec, actor) do
    case active_account(tenant_id, code: spec.code) do
      %Account{name: name, slot: nil} = account when name == spec.name ->
        Ledger.assign_account_slot(account, %{slot: slot}, tenant: tenant_id, actor: actor)

      %Account{} ->
        {:error, {:vat_account_conflict, spec.code}}

      nil ->
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant_id,
            source_system: "manual",
            source_id: "fork-vat:#{spec.code}",
            code: spec.code,
            name: spec.name,
            type: spec.type,
            sub_type: spec.sub_type,
            active: true,
            slot: slot
          },
          tenant: tenant_id,
          actor: actor
        )
    end
  end

  defp active_account(tenant_id, [{field, value}]) do
    Account
    |> Ash.Query.filter(^Ash.Expr.ref(field) == ^value and active == true)
    |> Ash.Query.limit(1)
    |> Ash.read_one(tenant: tenant_id, authorize?: false)
    |> case do
      {:ok, account} -> account
      {:error, _reason} -> nil
    end
  end
end
