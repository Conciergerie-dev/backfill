# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Accounts.Data do
  @moduledoc """
  Data loading and serialization helpers for the accounts API controller.
  """

  import Ash.Query

  alias Backfill.Ledger.Queries.AccountBalance
  alias Backfill.Resources.Finance.Account

  def serialize_account(%{id: id} = account) do
    %{
      "id" => id,
      "object" => "account",
      "data" => %{
        "code" => account.code,
        "name" => account.name,
        "account_type" => account.account_type,
        "is_active" => account.is_active,
        "balance" => account.balance,
        "normal_balance" => account.normal_balance
      }
    }
  end

  def serialize_show(account, tenant_id) do
    balance = get_account_balance(tenant_id, account.id, Date.utc_today())

    %{
      "id" => account.id,
      "object" => "account",
      "data" => %{
        "code" => account.code,
        "name" => account.name,
        "account_type" => to_string(account.type),
        "is_active" => account.active,
        "description" => account.description,
        "normal_balance" => normal_balance(account.type),
        "balance" => balance && Decimal.to_string(balance)
      }
    }
  end

  def fetch_accounts_with_balances(tenant_id, as_of_date, type_filter, active_filter, actor) do
    query =
      Account
      |> then(fn query ->
        if type_filter do
          filter(query, type == ^type_filter)
        else
          query
        end
      end)
      |> then(fn query ->
        case active_filter do
          nil -> query
          active? -> filter(query, active == ^active?)
        end
      end)
      |> sort(code: :asc)

    accounts = Ash.read!(query, actor: actor, tenant: tenant_id)

    Enum.map(accounts, fn account ->
      balance = get_account_balance(tenant_id, account.id, as_of_date)

      %{
        id: account.id,
        code: account.code,
        name: account.name,
        account_type: to_string(account.type),
        is_active: account.active,
        balance: balance && Decimal.to_string(balance),
        normal_balance: normal_balance(account.type)
      }
    end)
  end

  def parse_date(nil), do: {:ok, Date.utc_today()}

  def parse_date(date_str) when is_binary(date_str) do
    case Date.from_iso8601(date_str) do
      {:ok, date} -> {:ok, date}
      _ -> {:error, {:invalid_payload, %{as_of_date: "invalid date format, expected YYYY-MM-DD"}}}
    end
  end

  def parse_date(_date), do: {:error, {:invalid_payload, %{as_of_date: "must be a string"}}}

  def parse_boolean(nil, default), do: {:ok, default}
  def parse_boolean("true", _default), do: {:ok, true}
  def parse_boolean("false", _default), do: {:ok, false}

  def parse_boolean(_, _default),
    do: {:error, {:invalid_payload, %{active: "must be true or false"}}}

  defp get_account_balance(tenant_id, account_id, as_of_date) do
    case AccountBalance.balance_as_of_by_id(tenant_id, account_id, as_of_date) do
      %{balance: balance} -> balance
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp normal_balance(type) when type in ["asset", "expense", :asset, :expense], do: "debit"
  defp normal_balance(_), do: "credit"
end
