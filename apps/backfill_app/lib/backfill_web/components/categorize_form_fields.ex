# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.CategorizeFormFields do
  @moduledoc """
  Shared form fields for bank transaction categorization.

  Used in both single and bulk categorization panels.
  """
  use Phoenix.Component

  import BackfillWeb.CoreComponents, only: [icon: 1]

  @doc """
  Renders the transaction type selector dropdown.
  """
  attr(:form, :map, required: true, doc: "The form data map")
  attr(:name, :string, default: "transaction_type", doc: "Field name")

  def transaction_type_selector(assigns) do
    assigns = assign(assigns, :current_value, assigns.form[assigns.name])

    ~H"""
    <div>
      <label class="label">
        <span class="label-text font-medium">Transaction Type</span>
      </label>
      <select name={@name} class="select select-bordered w-full">
        <option value="expense" selected={@current_value == "expense"}>Expense</option>
        <option value="deposit" selected={@current_value == "deposit"}>Deposit / Revenue</option>
        <option value="transfer_out" selected={@current_value == "transfer_out"}>Transfer Out</option>
        <option value="transfer_in" selected={@current_value == "transfer_in"}>Transfer In</option>
        <option value="credit_card_payment" selected={@current_value == "credit_card_payment"}>Credit Card Payment</option>
        <option value="credit_card_charge" selected={@current_value == "credit_card_charge"}>Credit Card Charge</option>
        <option value="credit_card_credit" selected={@current_value == "credit_card_credit"}>Credit Card Credit</option>
        <option value="bank_fee" selected={@current_value == "bank_fee"}>Bank Fee</option>
        <option value="refund" selected={@current_value == "refund"}>Refund</option>
        <option value="invoice_payment" selected={@current_value == "invoice_payment"}>Invoice Payment</option>
        <option value="bill_payment" selected={@current_value == "bill_payment"}>Bill Payment</option>
      </select>
    </div>
    """
  end

  @doc """
  Renders the account selection dropdowns based on transaction type.
  """
  attr(:form, :map, required: true)
  attr(:expense_accounts, :list, default: [])
  attr(:revenue_accounts, :list, default: [])
  attr(:transfer_accounts, :list, default: [])

  def account_selector(assigns) do
    ~H"""
    <!-- Expense Account -->
    <%= if @form["transaction_type"] in ["expense", "bank_fee", "credit_card_charge", "credit_card_credit", "refund"] do %>
      <div>
        <label class="label">
          <span class="label-text font-medium">Expense Account</span>
        </label>
        <select name="expense_account_code" class="select select-bordered w-full">
          <option value="">Select an account...</option>
          <%= for account <- @expense_accounts do %>
            <option value={account.code} selected={@form["expense_account_code"] == account.code}>
              {account.code} - {account.name}
            </option>
          <% end %>
        </select>
      </div>
    <% end %>

    <!-- Income Account -->
    <%= if @form["transaction_type"] == "deposit" do %>
      <div>
        <label class="label">
          <span class="label-text font-medium">Income Account</span>
        </label>
        <select name="revenue_account_code" class="select select-bordered w-full">
          <option value="">Select an account...</option>
          <%= for account <- @revenue_accounts do %>
            <option value={account.code} selected={@form["revenue_account_code"] == account.code}>
              {account.code} - {account.name}
            </option>
          <% end %>
        </select>
      </div>
    <% end %>

    <!-- Transfer Account -->
    <%= if @form["transaction_type"] in ["transfer_out", "transfer_in"] do %>
      <div>
        <label class="label">
          <span class="label-text font-medium">
            <%= if @form["transaction_type"] == "transfer_out", do: "Transfer To", else: "Transfer From" %>
          </span>
        </label>
        <select name="transfer_account_code" class="select select-bordered w-full">
          <option value="">Select an account...</option>
          <%= for bank_account <- @transfer_accounts do %>
            <option value={bank_account.gl_account_code} selected={@form["transfer_account_code"] == bank_account.gl_account_code}>
              {bank_account.name} ({bank_account.institution_name})
            </option>
          <% end %>
        </select>
      </div>
    <% end %>

    <!-- Credit Card Account -->
    <%= if @form["transaction_type"] == "credit_card_payment" do %>
      <div>
        <label class="label">
          <span class="label-text font-medium">Credit Card Account</span>
        </label>
        <select name="transfer_account_code" class="select select-bordered w-full">
          <option value="">Select a credit card...</option>
          <%= for bank_account <- Enum.filter(@transfer_accounts, & &1.account_type == "credit_card") do %>
            <option value={bank_account.gl_account_code} selected={@form["transfer_account_code"] == bank_account.gl_account_code}>
              {bank_account.name} ({bank_account.institution_name})
            </option>
          <% end %>
        </select>
      </div>
    <% end %>
    """
  end

  @doc """
  Renders the category/memo input field.
  """
  attr(:form, :map, required: true)
  attr(:name, :string, default: "category")

  def category_input(assigns) do
    ~H"""
    <div>
      <label class="label">
        <span class="label-text font-medium">Category / Memo</span>
      </label>
      <input
        type="text"
        name={@name}
        value={@form["category"]}
        placeholder="e.g., Office Supplies, Client Dinner"
        class="input input-bordered w-full"
      />
    </div>
    """
  end

  @doc """
  Renders the "save as rule" checkbox (only for single transaction categorization).

  When checked, shows a green confirmation box summarizing the rule that will be created.
  """
  attr(:form, :map, required: true)
  attr(:merchant_name, :string, default: nil)
  attr(:description, :string, default: nil)
  attr(:account_label, :string, default: "Account")
  attr(:accounts, :list, default: [])
  attr(:current_account, :string, default: nil)
  attr(:party_options, :list, default: [])
  attr(:current_party, :string, default: nil)

  def save_as_rule_checkbox(assigns) do
    assigns =
      assigns
      |> assign(:account_name, find_option_name(assigns.accounts, assigns.current_account))
      |> assign(:party_name, find_option_name(assigns.party_options, assigns.current_party))
      |> assign(:txn_type_label, format_transaction_type(assigns.form["transaction_type"]))
      |> assign(
        :match_pattern,
        assigns.description || assigns.merchant_name || "this transaction"
      )

    ~H"""
    <div>
      <div class="form-control">
        <label class="label cursor-pointer justify-start gap-3">
          <input
            type="checkbox"
            name="save_as_rule"
            value="true"
            checked={@form["save_as_rule"]}
            class="checkbox checkbox-sm"
          />
          <span class="label-text text-sm">
            Save as rule using description "<span class="font-medium">{@match_pattern}</span>"
          </span>
        </label>
      </div>
      <%= if @form["save_as_rule"] do %>
        <div class="mt-2 rounded-lg border border-success/30 bg-success/5 px-4 py-3 text-sm">
          <div class="flex items-start gap-2">
            <span class="text-success mt-0.5">
              <.icon name="hero-check-circle-mini" class="size-4" />
            </span>
            <div>
              <p class="font-medium text-base-content">
                A posting rule will be created for new transaction descriptions matching
                "<span class="font-semibold">{@match_pattern}</span>"
              </p>
              <ul class="mt-1.5 space-y-0.5 text-base-content/70">
                <li>Type: <span class="font-medium text-base-content">{@txn_type_label}</span></li>
                <%= if @account_name do %>
                  <li>{@account_label}: <span class="font-medium text-base-content">{@account_name}</span></li>
                <% end %>
                <%= if @party_name do %>
                  <li>Customer/Vendor: <span class="font-medium text-base-content">{@party_name}</span></li>
                <% end %>
                <%= if @form["category"] && @form["category"] != "" do %>
                  <li>Memo: <span class="font-medium text-base-content">{@form["category"]}</span></li>
                <% end %>
              </ul>
            </div>
          </div>
        </div>
      <% end %>
    </div>
    """
  end

  defp find_option_name(_options, nil), do: nil
  defp find_option_name(_options, ""), do: nil

  defp find_option_name(options, id) when is_list(options) do
    case Enum.find(options, fn opt -> opt[:id] == id || opt.id == id end) do
      %{name: name} -> name
      _ -> nil
    end
  end

  defp find_option_name(_, _), do: nil

  defp format_transaction_type("expense"), do: "Expense"
  defp format_transaction_type("deposit"), do: "Deposit / Income"
  defp format_transaction_type("transfer_out"), do: "Transfer Out"
  defp format_transaction_type("transfer_in"), do: "Transfer In"
  defp format_transaction_type("credit_card_payment"), do: "Credit Card Payment"
  defp format_transaction_type("bank_fee"), do: "Bank Fee"
  defp format_transaction_type("refund"), do: "Refund"
  defp format_transaction_type("invoice_payment"), do: "Invoice Payment"
  defp format_transaction_type("bill_payment"), do: "Bill Payment"
  defp format_transaction_type(nil), do: "Expense"
  defp format_transaction_type(type), do: String.capitalize(type)

  @doc """
  Renders all categorization form fields together.

  This is a convenience function that renders all fields in the standard order.
  """
  attr(:form, :map, required: true)
  attr(:expense_accounts, :list, default: [])
  attr(:revenue_accounts, :list, default: [])
  attr(:transfer_accounts, :list, default: [])
  attr(:show_save_as_rule, :boolean, default: false)
  attr(:merchant_name, :string, default: nil)

  def categorize_fields(assigns) do
    ~H"""
    <div class="space-y-4">
      <.transaction_type_selector form={@form} />

      <.account_selector
        form={@form}
        expense_accounts={@expense_accounts}
        revenue_accounts={@revenue_accounts}
        transfer_accounts={@transfer_accounts}
      />

      <.category_input form={@form} />

      <%= if @show_save_as_rule do %>
        <.save_as_rule_checkbox form={@form} merchant_name={@merchant_name} />
      <% end %>
    </div>
    """
  end
end
