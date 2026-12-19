# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Vat.Accounts do
  @moduledoc """
  Fork: the VAT accounts of the French chart, created when first needed. An existing account with
  the exact code and name is reused; one with the code under another name is never touched.
  """

  require Ash.Query
  require Logger

  alias Backfill.Domains.Ledger
  alias Backfill.Repo
  alias Backfill.Resources.Finance.Account
  alias Backfill.Resources.Tenant
  alias Backfill.Vat.Deduction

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

  @doc """
  Read-only check: true when `slot` is already assigned to an active account or can be
  provisioned by `ensure/3` without conflicting with an existing account code.
  """
  @spec provisionable?(String.t(), String.t()) :: boolean()
  def provisionable?(tenant_id, slot) when is_map_key(@accounts, slot) do
    spec = Map.fetch!(@accounts, slot)

    case active_account(tenant_id, slot: slot) do
      %Account{} ->
        true

      nil ->
        case account_by_code(tenant_id, spec.code) do
          nil -> true
          %Account{active: true, name: name, slot: nil} when name == spec.name -> true
          %Account{} -> false
        end
    end
  end

  @doc """
  Creates the deductible VAT account when a purchase carries VAT and the company deducts it.
  Never blocks the purchase: a failure is logged and the approval check asks for the account.
  """
  @spec ensure_for_purchase(map(), Backfill.Actor.t(), [map()]) :: :ok
  def ensure_for_purchase(tenant, _actor, lines) do
    # The account follows from the admin's VAT setting, not from the approver's rights:
    # an API key that may approve documents may not create accounts.
    with true <- Enum.any?(lines, &vat_line?/1),
         setting when setting == :full or is_tuple(setting) <- current_setting(tenant),
         {:error, reason} <- ensure(tenant.id, "tax_recoverable", Backfill.Actor.system()) do
      Logger.warning("VAT account not created: #{inspect(error_code(reason))}")
    end

    :ok
  end

  @doc "True when a purchase carries VAT and the company has not chosen whether it deducts it."
  @spec deduction_missing?(map(), [map()]) :: boolean()
  def deduction_missing?(tenant, lines),
    do: Enum.any?(lines, &vat_line?/1) and current_setting(tenant) == :unset

  defp vat_line?(line) do
    line_type = line["line_type"] || line[:line_type]
    amount = line["tax_amount"] || line[:tax_amount] || line["amount"] || line[:amount]

    to_string(line_type) == "tax" and not zero?(amount)
  end

  defp zero?(nil), do: true

  defp zero?(amount) do
    case Decimal.cast(amount) do
      {:ok, decimal} -> Decimal.equal?(decimal, 0)
      :error -> true
    end
  end

  defp current_setting(tenant) do
    # tenants is row-level secured: read it inside the company's own context.
    case Repo.with_tenant(tenant.id, fn -> Repo.get(Tenant, tenant.id) end) do
      %Tenant{vat_settings: settings} -> Deduction.setting(settings)
      nil -> :unset
    end
  end

  defp error_code({:vat_account_conflict, code}), do: {:vat_account_conflict, code}
  defp error_code(%{__struct__: module}), do: module
  defp error_code(other) when is_atom(other), do: other
  defp error_code(_other), do: :error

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

  defp account_by_code(tenant_id, code) do
    Account
    |> Ash.Query.filter(code == ^code)
    |> Ash.Query.limit(1)
    |> Ash.read_one(tenant: tenant_id, authorize?: false)
    |> case do
      {:ok, account} -> account
      {:error, _reason} -> nil
    end
  end
end
