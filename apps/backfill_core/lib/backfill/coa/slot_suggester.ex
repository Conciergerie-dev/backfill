# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.COA.SlotSuggester do
  @moduledoc """
  Suggests semantic slots for accounts based on their names and types.

  Used primarily when importing accounts from destination systems (QBO, NetSuite, Xero)
  to help users quickly assign slots to imported accounts.

  ## Pattern Matching

  Suggestions are made by matching account names against known patterns:
  - "Accounts Receivable" → `ar`
  - "Revenue", "Sales" → `revenue`
  - "Stripe Clearing" → `stripe_clearing`

  The confidence level indicates how certain the suggestion is:
  - `:high` - Strong match (exact or very common pattern)
  - `:medium` - Reasonable match (common terms)
  - `:low` - Weak match (type-based fallback)
  """

  @slot_patterns [
    # High confidence patterns - exact or near-exact matches
    {"accounts receivable", "ar", :high},
    {"a/r", "ar", :high},
    {"receivable", "ar", :medium},
    {"accounts payable", "ap", :high},
    {"a/p", "ap", :high},
    {"payable", "ap", :medium},
    {"stripe clearing", "stripe_clearing", :high},
    {"stripe holding", "stripe_clearing", :high},
    {"payment processor clearing", "stripe_clearing", :medium},
    {"payment gateway clearing", "stripe_clearing", :medium},
    {"stripe fee", "stripe_fees", :high},
    {"stripe processing", "stripe_fees", :high},
    {"payment processing fee", "stripe_fees", :medium},
    {"merchant fee", "stripe_fees", :medium},
    {"credit card fee", "stripe_fees", :medium},
    {"sales tax", "tax", :high},
    {"tax payable", "tax", :high},
    {"vat payable", "tax", :high},
    {"gst payable", "tax", :high},
    {"tax collected", "tax", :medium},
    {"shipping income", "shipping_income", :high},
    {"shipping revenue", "shipping_income", :high},
    {"freight income", "shipping_income", :high},
    {"freight revenue", "shipping_income", :high},
    {"revenue", "revenue", :medium},
    {"sales", "revenue", :medium},
    {"income", "revenue", :low},
    {"subscription revenue", "revenue", :high},
    {"service revenue", "revenue", :high},
    {"product sales", "revenue", :high},
    {"commission", "revenue", :medium},
    {"cash", "cash", :medium},
    {"operating cash", "cash", :high},
    {"petty cash", "cash", :medium},
    {"cash on hand", "cash", :high},
    {"bank", "bank", :medium},
    {"checking", "bank", :medium},
    {"savings", "bank", :low},
    {"operating account", "bank", :medium},
    {"credit card", "credit_card", :high},
    {"amex", "credit_card", :high},
    {"american express", "credit_card", :high},
    {"visa", "credit_card", :medium},
    {"mastercard", "credit_card", :medium},
    {"owner draw", "owner_equity", :high},
    {"owner's draw", "owner_equity", :high},
    {"owners draw", "owner_equity", :high},
    {"member draw", "owner_equity", :high},
    {"shareholder distribution", "owner_equity", :high},
    {"owner equity", "owner_equity", :high},
    {"owner's equity", "owner_equity", :high},
    {"member's equity", "owner_equity", :high},
    {"retained earnings", "owner_equity", :medium},
    {"inventory", "inventory", :high},
    {"merchandise", "inventory", :medium},
    {"stock", "inventory", :low},
    {"cost of goods", "cogs", :high},
    {"cogs", "cogs", :high},
    {"cost of sales", "cogs", :high},
    {"refund", "refund_expense", :high},
    {"return expense", "refund_expense", :high},
    {"customer refund", "refund_expense", :high},
    {"chargeback", "dispute_expense", :high},
    {"dispute", "dispute_expense", :high},
    {"discount", "discount", :high},
    {"coupon", "discount", :medium},
    {"promotion", "discount", :low},
    {"shipping cost", "shipping_cost", :high},
    {"shipping expense", "shipping_cost", :high},
    {"freight cost", "shipping_cost", :high},
    {"freight expense", "shipping_cost", :high},
    {"fulfillment cost", "shipping_cost", :medium},
    {"uncategorized expense", "expense", :high},
    {"miscellaneous expense", "expense", :high},
    {"other expense", "expense", :medium},
    {"expense", "expense", :low},
    {"operating expense", "expense", :medium},
    {"general expense", "expense", :medium}
  ]

  @type suggestion :: %{
          slot: String.t(),
          confidence: :high | :medium | :low,
          reason: String.t()
        }

  @doc """
  Suggests a slot for an account based on its name and type.

  Returns `{:ok, suggestion}` with the best matching slot,
  or `{:none, nil}` if no reasonable suggestion can be made.

  ## Examples

      iex> suggest_slot("Accounts Receivable", "asset")
      {:ok, %{slot: "ar", confidence: :high, reason: "Name matches 'accounts receivable'"}}

      iex> suggest_slot("Stripe Clearing Account", "asset")
      {:ok, %{slot: "stripe_clearing", confidence: :high, reason: "Name matches 'stripe clearing'"}}

      iex> suggest_slot("Misc Asset", "asset")
      {:none, nil}
  """
  @spec suggest_slot(String.t(), String.t() | nil) :: {:ok, suggestion()} | {:none, nil}
  def suggest_slot(name, type \\ nil) when is_binary(name) do
    normalized_name = String.downcase(name)
    pattern_match = find_pattern_match(normalized_name)
    type_suggestion = type_based_suggestion(type)

    cond do
      normalized_name in ["gst", "vat"] ->
        {:ok,
         %{
           slot: "tax",
           confidence: :high,
           reason: "Name matches '#{normalized_name}'"
         }}

      is_nil(pattern_match) and is_nil(type_suggestion) ->
        {:none, nil}

      is_nil(pattern_match) ->
        {:ok, type_suggestion}

      true ->
        {pattern, slot, confidence} = pattern_match

        {:ok,
         %{
           slot: slot,
           confidence: confidence,
           reason: "Name matches '#{pattern}'"
         }}
    end
  end

  @doc """
  Suggests slots for multiple accounts at once.

  Returns a map of account identifiers to suggestions.

  ## Examples

      accounts = [
        %{id: "1", name: "Accounts Receivable", type: "asset"},
        %{id: "2", name: "Revenue", type: "revenue"}
      ]
      suggest_slots_bulk(accounts)
      # => %{"1" => %{slot: "ar", ...}, "2" => %{slot: "revenue", ...}}
  """
  @spec suggest_slots_bulk([map()]) :: %{String.t() => suggestion() | nil}
  def suggest_slots_bulk(accounts) when is_list(accounts) do
    accounts
    |> Enum.map(fn account ->
      id = Map.get(account, :id) || Map.get(account, "id")
      name = Map.get(account, :name) || Map.get(account, "name") || ""
      type = Map.get(account, :type) || Map.get(account, "type")

      suggestion =
        case suggest_slot(name, type) do
          {:ok, s} -> s
          {:none, nil} -> nil
        end

      {id, suggestion}
    end)
    |> Map.new()
  end

  @doc """
  Returns all accounts from a list that have high-confidence slot suggestions.
  """
  @spec high_confidence_suggestions([map()]) :: [map()]
  def high_confidence_suggestions(accounts) when is_list(accounts) do
    suggestions = suggest_slots_bulk(accounts)

    accounts
    |> Enum.filter(fn account ->
      id = Map.get(account, :id) || Map.get(account, "id")

      case Map.get(suggestions, id) do
        %{confidence: :high} -> true
        _ -> false
      end
    end)
    |> Enum.map(fn account ->
      id = Map.get(account, :id) || Map.get(account, "id")
      Map.put(account, :suggested_slot, Map.get(suggestions, id))
    end)
  end

  @doc """
  Validates that all required slots have accounts assigned.

  Returns `{:ok, :complete}` if all required slots are covered,
  or `{:incomplete, missing_slots}` with the list of unassigned slots.
  """
  @spec check_slot_coverage([map()], [String.t()]) ::
          {:ok, :complete} | {:incomplete, [String.t()]}
  def check_slot_coverage(accounts, required_slots)
      when is_list(accounts) and is_list(required_slots) do
    assigned_slots =
      accounts
      |> Enum.map(&(Map.get(&1, :slot) || Map.get(&1, "slot")))
      |> Enum.reject(&is_nil/1)
      |> MapSet.new()

    missing =
      required_slots
      |> Enum.reject(&MapSet.member?(assigned_slots, &1))

    case missing do
      [] -> {:ok, :complete}
      slots -> {:incomplete, slots}
    end
  end

  @doc """
  Returns the default required slots for policy execution.

  Core slots are universal accounting concepts only.
  Connector-specific slots (like stripe_clearing, stripe_fees) are
  required only when those connectors are configured.
  """
  @spec default_required_slots() :: [String.t()]
  def default_required_slots do
    # Core slots required for most document processing
    ["ar", "revenue", "cash"]
  end

  # Private functions

  defp find_pattern_match(normalized_name) do
    @slot_patterns
    |> Enum.sort_by(fn {_, _, confidence} ->
      case confidence do
        :high -> 0
        :medium -> 1
        :low -> 2
      end
    end)
    |> Enum.find(fn {pattern, _slot, _confidence} ->
      String.contains?(normalized_name, pattern)
    end)
  end

  defp type_based_suggestion("revenue"),
    do: %{slot: "revenue", confidence: :low, reason: "Account type is revenue"}

  defp type_based_suggestion("expense"),
    do: %{slot: "expense", confidence: :low, reason: "Account type is expense"}

  defp type_based_suggestion(_), do: nil
end
