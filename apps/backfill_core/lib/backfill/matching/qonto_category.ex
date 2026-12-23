# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Matching.QontoCategory do
  @moduledoc """
  Fork: the expense account a Qonto category points at, for outflows no rule matches.

  Qonto sends its default cash flow categories in the organization's language, or its former
  codes on older transactions. Left to a person: taxes, salaries and transfers, whose account
  the category does not tell, unknown categories, and amounts that may be a fixed asset.
  """

  import Ecto.Query

  alias Backfill.Repo
  alias Backfill.Resources.Finance.Account

  # 500 EUR before VAT: above it, French rules may ask to capitalize the purchase.
  @max_amount Decimal.new(600)

  # Codes of the French chart, by order of preference. Vague categories go to 618, on purpose
  # one place to look at rather than a precise account that would be wrong.
  @accounts [
    {~w(651 6181 618), ["dépenses liées aux technologies", "online_service", "subscription"]},
    {~w(6063 606), ["it_and_electronics", "hardware_and_equipment"]},
    {~w(6064 606), ["office_supply"]},
    {~w(6256 6257 625),
     ["frais de nourriture et boissons", "food_and_grocery", "restaurant_and_bar"]},
    {~w(6251 625), ["déplacements", "transport", "hotel_and_lodging", "gas_station"]},
    {~w(6132 613), ["office_rental"]},
    {~w(6061 606), ["utility"]},
    {~w(616), ["insurance"]},
    {~w(6226 622), ["legal_and_accounting"]},
    {~w(626), ["logistics"]},
    {~w(627), ["fees"]},
    {~w(618),
     [
       "dépenses liées au marketing",
       "dépenses opérationnelles",
       "dépenses administratives",
       "marketing",
       "other_service",
       "other_expense"
     ]}
  ]
  @codes for {codes, categories} <- @accounts,
             category <- categories,
             into: %{},
             do: {category, codes}

  @doc "The active expense account for a Qonto outflow's category, or nil."
  @spec account(map(), Ecto.UUID.t()) :: Account.t() | nil
  def account(
        %{source_system: "qonto", transaction_type: "expense", amount: %Decimal{}} = txn,
        tenant_id
      ) do
    with true <- Decimal.negative?(txn.amount),
         :lt <- Decimal.compare(Decimal.abs(txn.amount), @max_amount),
         codes when is_list(codes) <- @codes[normalize(txn.category)] do
      accounts =
        from(a in Account,
          where:
            a.tenant_id == ^tenant_id and a.code in ^codes and a.type == "expense" and
              a.active == true
        )
        |> Repo.all()

      Enum.find_value(codes, fn code -> Enum.find(accounts, &(&1.code == code)) end)
    else
      _left_to_a_person -> nil
    end
  end

  def account(_txn, _tenant_id), do: nil

  @doc "True when the transaction's account still is the one its category gave."
  @spec deduced?(map()) :: boolean()
  def deduced?(%{
        expense_account_id: id,
        metadata: %{"matched_category" => %{"account_id" => id}}
      })
      when is_binary(id),
      do: true

  def deduced?(_txn), do: false

  defp normalize(category) when is_binary(category),
    do: category |> String.trim() |> String.downcase()

  defp normalize(_category), do: nil
end
