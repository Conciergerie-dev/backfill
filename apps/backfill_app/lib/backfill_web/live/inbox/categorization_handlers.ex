# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.InboxLive.CategorizationHandlers do
  @moduledoc """
  Event handlers for bank transaction categorization within the inbox.

  All public functions accept `(params, socket)` or `(socket)` and return
  `{:noreply, socket}` — intended to be called from
  `InboxLive.handle_event/3` delegation clauses.
  """
  import Phoenix.LiveView, only: [clear_flash: 1, put_flash: 3]
  import Phoenix.Component, only: [assign: 3]

  alias Backfill.Domains.Banking
  alias Backfill.Finance.BankTransactionPostingService
  alias Backfill.Matching.RuleMatcher

  require Logger

  # ============================================================================
  # handle_event delegates
  # ============================================================================

  def handle_categorize_form_change(params, socket) do
    form = socket.assigns.categorize_form

    categorize_form =
      form
      |> Map.merge(%{
        "transaction_type" => params["transaction_type"] || form["transaction_type"],
        "expense_account_id" => params["expense_account_id"] || form["expense_account_id"],
        "revenue_account_id" => params["revenue_account_id"] || form["revenue_account_id"],
        "transfer_account_id" => params["transfer_account_id"] || form["transfer_account_id"],
        "category" => params["category"] || form["category"],
        "save_as_rule" => params["save_as_rule"] == "true"
      })

    {:noreply, assign(socket, :categorize_form, categorize_form)}
  end

  def handle_apply_suggestion(%{"type" => type} = params, socket) do
    account_id = params["account_id"]

    account_field =
      case type do
        "expense" -> "expense_account_id"
        "bank_fee" -> "expense_account_id"
        "deposit" -> "revenue_account_id"
        "refund" -> "revenue_account_id"
        _ -> nil
      end

    categorize_form =
      socket.assigns.categorize_form
      |> Map.put("transaction_type", type)
      |> then(fn form ->
        if account_field, do: Map.put(form, account_field, account_id), else: form
      end)

    {:noreply, assign(socket, :categorize_form, categorize_form)}
  end

  def handle_dismiss_suggestion(_params, socket) do
    {:noreply, socket}
  end

  def handle_categorize_transaction(_params, socket) do
    form = socket.assigns.categorize_form
    tenant_id = socket.assigns.tenant.id
    actor = socket.assigns[:actor]
    transaction = socket.assigns.detail
    categorization_attrs = build_categorization_attrs(form, tenant_id)

    # A rule without an account would answer nothing, and take the name of the right one.
    with :ok <-
           if(form["save_as_rule"],
             do: BankTransactionPostingService.validate_required_account(categorization_attrs),
             else: :ok
           ),
         {:ok, updated} <-
           Banking.categorize_bank_transaction(transaction, categorization_attrs, actor: actor) do
      applied = if form["save_as_rule"], do: apply_to_similar(updated, socket, tenant_id, actor)
      send(self(), :reload_and_advance)

      if applied == :error,
        do:
          {:noreply,
           put_flash(
             socket,
             :error,
             "Transaction categorized, but not the similar ones: no rule could be saved for them"
           )},
        else:
          {:noreply,
           socket |> clear_flash() |> put_flash(:info, "Transaction categorized successfully")}
    else
      {:error, message} when is_binary(message) ->
        {:noreply, put_flash(socket, :error, message)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed to categorize: #{inspect(reason)}")}
    end
  end

  # Alias for "post_transaction" event — same logic as categorize
  def handle_post_transaction(params, socket) do
    handle_categorize_transaction(params, socket)
  end

  # ============================================================================
  # SearchableSelect handle_info delegates
  # ============================================================================

  def handle_select_account_info(%{id: account_id}, socket) do
    form = socket.assigns.categorize_form || %{}
    txn_type = form["transaction_type"] || "expense"

    updated_form =
      case txn_type do
        type when type in ["expense", "bank_fee", "refund"] ->
          Map.put(form, "expense_account_id", account_id)

        "deposit" ->
          Map.put(form, "revenue_account_id", account_id)

        type when type in ["transfer_in", "transfer_out", "credit_card_payment"] ->
          Map.put(form, "transfer_account_id", account_id)

        _ ->
          Map.put(form, "expense_account_id", account_id)
      end

    {:noreply, assign(socket, :categorize_form, updated_form)}
  end

  def handle_select_party_info(%{id: party_id}, socket) do
    {customer_id, vendor_id} =
      case String.split(to_string(party_id), ":", parts: 2) do
        ["customer", id] -> {id, nil}
        ["vendor", id] -> {nil, id}
        _ -> {nil, nil}
      end

    form = socket.assigns.categorize_form || %{}

    updated_form =
      form
      |> Map.put("customer_id", customer_id)
      |> Map.put("vendor_id", vendor_id)

    {:noreply, assign(socket, :categorize_form, updated_form)}
  end

  # ============================================================================
  # Private helpers
  # ============================================================================

  defp build_categorization_attrs(form, _tenant_id) do
    base_attrs = %{
      transaction_type: form["transaction_type"],
      category: form["category"],
      customer_id: form["customer_id"],
      vendor_id: form["vendor_id"]
    }

    case form["transaction_type"] do
      type when type in ["expense", "bank_fee", "refund"] ->
        Map.put(base_attrs, :expense_account_id, form["expense_account_id"])

      "deposit" ->
        Map.put(base_attrs, :revenue_account_id, form["revenue_account_id"])

      type when type in ["transfer_out", "transfer_in", "credit_card_payment"] ->
        Map.put(base_attrs, :transfer_account_id, form["transfer_account_id"])

      _ ->
        base_attrs
    end
  end

  # Applied here and not left to the rule worker, so the group is gone when the list reloads.
  defp apply_to_similar(categorized, socket, tenant_id, actor) do
    with %{} = rule <- create_categorization_rule(categorized, tenant_id, actor) do
      for id <- socket.assigns.similar_ids,
          {:ok, %{status: :pending} = txn} <-
            [Banking.get_bank_transaction(id, tenant: tenant_id, actor: actor)] do
        RuleMatcher.apply_rule(txn, rule, %{id: tenant_id})
      end
    end
  end

  defp create_categorization_rule(transaction, tenant_id, actor) do
    match_pattern = transaction.description || transaction.merchant_name

    if match_pattern && String.length(String.trim(match_pattern)) > 2 do
      tenant = %{id: tenant_id}
      rule_name = "Auto: #{String.slice(String.trim(match_pattern), 0, 80)}"

      case RuleMatcher.create_rule_from_transaction(transaction, rule_name, tenant,
             priority: 50,
             actor: actor
           ) do
        {:ok, rule} ->
          rule

        {:error, reason} ->
          Logger.warning("Failed to create categorization rule: #{inspect(reason)}")
          :error
      end
    else
      :error
    end
  end
end
