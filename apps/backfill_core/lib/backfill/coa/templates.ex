# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.COA.Templates do
  @moduledoc """
  Chart of Accounts templates for different business models.

  Templates provide pre-configured account sets with slot assignments,
  making it easy for tenants to set up their chart of accounts.

  ## Template Categories
  - `saas` - SaaS / Software companies with subscription revenue
  - `ecommerce` - E-commerce / Retail with product sales
  - `services` - Professional services with hourly/project billing
  - `marketplace` - Platform/marketplace with commission revenue

  ## Usage

      # Get all templates
      Templates.list_templates()

      # Get a specific template
      Templates.get_template("saas")

      # Apply a template to a tenant
      Templates.apply_template(tenant_id, "saas")
  """

  require Logger

  alias Backfill.Repo
  alias Backfill.Resources.Finance.Account
  require Ash.Query

  # Accounts shared across all templates: equity, additional liabilities/assets, expense breakdowns
  @common_accounts [
    # Equity
    %{
      code: "3000",
      name: "Owner's Equity",
      type: "equity",
      sub_type: "owner_equity",
      slot: "owner_equity"
    },
    %{
      code: "3100",
      name: "Retained Earnings",
      type: "equity",
      sub_type: "retained_earnings",
      slot: nil
    },
    %{
      code: "3900",
      name: "Opening Balance Equity",
      type: "equity",
      sub_type: "opening_balance",
      slot: "opening_balance_equity"
    },
    # Additional liabilities
    %{
      code: "2100",
      name: "Credit Card",
      type: "liability",
      sub_type: "credit_card",
      slot: "credit_card"
    },
    %{
      code: "2300",
      name: "Payroll Liabilities",
      type: "liability",
      sub_type: "other_current_liability",
      slot: nil
    },
    # Additional assets
    %{
      code: "1300",
      name: "Prepaid Expenses",
      type: "asset",
      sub_type: "other_current_asset",
      slot: nil
    },
    # Other revenue
    %{
      code: "4800",
      name: "Interest Income",
      type: "revenue",
      sub_type: "other_income",
      slot: nil
    },
    %{
      code: "4700",
      name: "Realized Foreign Exchange Gain",
      type: "revenue",
      sub_type: "other_income",
      slot: "realized_fx_gain"
    },
    %{
      code: "4710",
      name: "Unrealized Foreign Exchange Gain",
      type: "revenue",
      sub_type: "other_income",
      slot: "unrealized_fx_gain"
    },
    %{
      code: "4200",
      name: "Shipping Income",
      type: "revenue",
      sub_type: "income",
      slot: "shipping_income"
    },
    %{
      code: "5200",
      name: "Shipping & Fulfillment Costs",
      type: "expense",
      sub_type: "expense",
      slot: "shipping_cost"
    },
    # Expense breakdowns
    %{code: "6400", name: "Payroll Expenses", type: "expense", sub_type: "expense", slot: nil},
    %{code: "6500", name: "Rent & Lease", type: "expense", sub_type: "expense", slot: nil},
    %{code: "6600", name: "Insurance", type: "expense", sub_type: "expense", slot: nil},
    %{
      code: "6700",
      name: "Marketing & Advertising",
      type: "expense",
      sub_type: "expense",
      slot: nil
    },
    %{
      code: "6800",
      name: "Software & Subscriptions",
      type: "expense",
      sub_type: "expense",
      slot: nil
    },
    %{
      code: "6900",
      name: "Office Supplies & Expenses",
      type: "expense",
      sub_type: "expense",
      slot: nil
    },
    %{
      code: "7000",
      name: "Legal & Professional Fees",
      type: "expense",
      sub_type: "expense",
      slot: nil
    },
    %{code: "7100", name: "Travel & Meals", type: "expense", sub_type: "expense", slot: nil},
    %{code: "7200", name: "Depreciation", type: "expense", sub_type: "expense", slot: nil},
    %{
      code: "7300",
      name: "Realized Foreign Exchange Loss",
      type: "expense",
      sub_type: "other_expense",
      slot: "realized_fx_loss"
    },
    %{
      code: "7310",
      name: "Unrealized Foreign Exchange Loss",
      type: "expense",
      sub_type: "other_expense",
      slot: "unrealized_fx_loss"
    }
  ]

  @saas_template [
                   %{
                     code: "1000",
                     name: "Operating Cash",
                     type: "asset",
                     sub_type: "bank",
                     slot: "cash"
                   },
                   %{
                     code: "1050",
                     name: "Stripe Clearing",
                     type: "asset",
                     sub_type: "other_current_asset",
                     slot: "stripe_clearing"
                   },
                   %{
                     code: "1100",
                     name: "Bank Account",
                     type: "asset",
                     sub_type: "bank",
                     slot: "bank"
                   },
                   %{
                     code: "1200",
                     name: "Accounts Receivable",
                     type: "asset",
                     sub_type: "accounts_receivable",
                     slot: "ar"
                   },
                   %{
                     code: "2000",
                     name: "Accounts Payable",
                     type: "liability",
                     sub_type: "accounts_payable",
                     slot: "ap"
                   },
                   %{
                     code: "2200",
                     name: "Sales Tax Payable",
                     type: "liability",
                     sub_type: "other_current_liability",
                     slot: "tax"
                   },
                   %{
                     code: "4000",
                     name: "Subscription Revenue",
                     type: "revenue",
                     sub_type: "income",
                     slot: "revenue"
                   },
                   %{
                     code: "4900",
                     name: "Discounts",
                     type: "revenue",
                     sub_type: "income",
                     slot: "discount"
                   },
                   %{
                     code: "6000",
                     name: "Operating Expenses",
                     type: "expense",
                     sub_type: "expense",
                     slot: "expense"
                   },
                   %{
                     code: "6100",
                     name: "Stripe Processing Fees",
                     type: "expense",
                     sub_type: "expense",
                     slot: "stripe_fees"
                   },
                   %{
                     code: "6200",
                     name: "Refunds & Returns",
                     type: "expense",
                     sub_type: "expense",
                     slot: "refund_expense"
                   },
                   %{
                     code: "6300",
                     name: "Chargebacks",
                     type: "expense",
                     sub_type: "expense",
                     slot: "dispute_expense"
                   }
                 ] ++ @common_accounts

  @ecommerce_template [
                        %{
                          code: "1000",
                          name: "Operating Cash",
                          type: "asset",
                          sub_type: "bank",
                          slot: "cash"
                        },
                        %{
                          code: "1050",
                          name: "Stripe Clearing",
                          type: "asset",
                          sub_type: "other_current_asset",
                          slot: "stripe_clearing"
                        },
                        %{
                          code: "1100",
                          name: "Bank Account",
                          type: "asset",
                          sub_type: "bank",
                          slot: "bank"
                        },
                        %{
                          code: "1200",
                          name: "Accounts Receivable",
                          type: "asset",
                          sub_type: "accounts_receivable",
                          slot: "ar"
                        },
                        %{
                          code: "1400",
                          name: "Inventory",
                          type: "asset",
                          sub_type: "other_current_asset",
                          slot: "inventory"
                        },
                        %{
                          code: "2000",
                          name: "Accounts Payable",
                          type: "liability",
                          sub_type: "accounts_payable",
                          slot: "ap"
                        },
                        %{
                          code: "2200",
                          name: "Sales Tax Payable",
                          type: "liability",
                          sub_type: "other_current_liability",
                          slot: "tax"
                        },
                        %{
                          code: "4000",
                          name: "Product Sales",
                          type: "revenue",
                          sub_type: "income",
                          slot: "revenue"
                        },
                        %{
                          code: "4900",
                          name: "Discounts & Coupons",
                          type: "revenue",
                          sub_type: "income",
                          slot: "discount"
                        },
                        %{
                          code: "5000",
                          name: "Cost of Goods Sold",
                          type: "expense",
                          sub_type: "cogs",
                          slot: "cogs"
                        },
                        %{
                          code: "6000",
                          name: "Operating Expenses",
                          type: "expense",
                          sub_type: "expense",
                          slot: "expense"
                        },
                        %{
                          code: "6100",
                          name: "Stripe Processing Fees",
                          type: "expense",
                          sub_type: "expense",
                          slot: "stripe_fees"
                        },
                        %{
                          code: "6200",
                          name: "Refunds & Returns",
                          type: "expense",
                          sub_type: "expense",
                          slot: "refund_expense"
                        },
                        %{
                          code: "6300",
                          name: "Chargebacks",
                          type: "expense",
                          sub_type: "expense",
                          slot: "dispute_expense"
                        }
                      ] ++ @common_accounts

  @services_template [
                       %{
                         code: "1000",
                         name: "Operating Cash",
                         type: "asset",
                         sub_type: "bank",
                         slot: "cash"
                       },
                       %{
                         code: "1050",
                         name: "Stripe Clearing",
                         type: "asset",
                         sub_type: "other_current_asset",
                         slot: "stripe_clearing"
                       },
                       %{
                         code: "1100",
                         name: "Bank Account",
                         type: "asset",
                         sub_type: "bank",
                         slot: "bank"
                       },
                       %{
                         code: "1200",
                         name: "Accounts Receivable",
                         type: "asset",
                         sub_type: "accounts_receivable",
                         slot: "ar"
                       },
                       %{
                         code: "2000",
                         name: "Accounts Payable",
                         type: "liability",
                         sub_type: "accounts_payable",
                         slot: "ap"
                       },
                       %{
                         code: "2200",
                         name: "Sales Tax Payable",
                         type: "liability",
                         sub_type: "other_current_liability",
                         slot: "tax"
                       },
                       %{
                         code: "4000",
                         name: "Service Revenue",
                         type: "revenue",
                         sub_type: "income",
                         slot: "revenue"
                       },
                       %{
                         code: "4900",
                         name: "Discounts",
                         type: "revenue",
                         sub_type: "income",
                         slot: "discount"
                       },
                       %{
                         code: "6000",
                         name: "Operating Expenses",
                         type: "expense",
                         sub_type: "expense",
                         slot: "expense"
                       },
                       %{
                         code: "6100",
                         name: "Payment Processing Fees",
                         type: "expense",
                         sub_type: "expense",
                         slot: "stripe_fees"
                       },
                       %{
                         code: "6200",
                         name: "Refunds & Adjustments",
                         type: "expense",
                         sub_type: "expense",
                         slot: "refund_expense"
                       },
                       %{
                         code: "6300",
                         name: "Chargebacks",
                         type: "expense",
                         sub_type: "expense",
                         slot: "dispute_expense"
                       }
                     ] ++ @common_accounts

  @marketplace_template [
                          %{
                            code: "1000",
                            name: "Operating Cash",
                            type: "asset",
                            sub_type: "bank",
                            slot: "cash"
                          },
                          %{
                            code: "1050",
                            name: "Stripe Clearing",
                            type: "asset",
                            sub_type: "other_current_asset",
                            slot: "stripe_clearing"
                          },
                          %{
                            code: "1100",
                            name: "Bank Account",
                            type: "asset",
                            sub_type: "bank",
                            slot: "bank"
                          },
                          %{
                            code: "1200",
                            name: "Platform Receivables",
                            type: "asset",
                            sub_type: "accounts_receivable",
                            slot: "ar"
                          },
                          %{
                            code: "2000",
                            name: "Seller Payables",
                            type: "liability",
                            sub_type: "accounts_payable",
                            slot: "ap"
                          },
                          %{
                            code: "2200",
                            name: "Sales Tax Payable",
                            type: "liability",
                            sub_type: "other_current_liability",
                            slot: "tax"
                          },
                          %{
                            code: "4000",
                            name: "Platform Commission",
                            type: "revenue",
                            sub_type: "income",
                            slot: "revenue"
                          },
                          %{
                            code: "4100",
                            name: "Platform Fees",
                            type: "revenue",
                            sub_type: "income",
                            slot: nil
                          },
                          %{
                            code: "4900",
                            name: "Discounts & Promotions",
                            type: "revenue",
                            sub_type: "income",
                            slot: "discount"
                          },
                          %{
                            code: "6000",
                            name: "Operating Expenses",
                            type: "expense",
                            sub_type: "expense",
                            slot: "expense"
                          },
                          %{
                            code: "6100",
                            name: "Payment Processing Fees",
                            type: "expense",
                            sub_type: "expense",
                            slot: "stripe_fees"
                          },
                          %{
                            code: "6200",
                            name: "Refunds & Adjustments",
                            type: "expense",
                            sub_type: "expense",
                            slot: "refund_expense"
                          },
                          %{
                            code: "6300",
                            name: "Chargebacks",
                            type: "expense",
                            sub_type: "expense",
                            slot: "dispute_expense"
                          }
                        ] ++ @common_accounts

  @templates %{
    "saas" => %{
      key: "saas",
      name: "SaaS / Software",
      description: "Subscription-based software business with recurring revenue",
      highlights:
        "Includes subscription revenue tracking, Stripe clearing, and processing fee accounts",
      accounts: @saas_template
    },
    "ecommerce" => %{
      key: "ecommerce",
      name: "E-commerce / Retail",
      description: "Product sales with inventory and cost of goods sold",
      highlights: "Adds Inventory and Cost of Goods Sold accounts for tracking product margins",
      accounts: @ecommerce_template
    },
    "services" => %{
      key: "services",
      name: "Professional Services",
      description: "Consulting, agency, or service-based business",
      highlights: "Streamlined setup for time & project billing without inventory complexity",
      accounts: @services_template
    },
    "marketplace" => %{
      key: "marketplace",
      name: "Marketplace / Platform",
      description: "Two-sided marketplace with commission-based revenue",
      highlights: "Separates platform commission from seller payables for two-sided accounting",
      accounts: @marketplace_template
    }
  }

  @template_order ~w(saas ecommerce services marketplace)

  @doc """
  Returns all available COA templates in display order.
  """
  def list_templates do
    Enum.map(@template_order, fn key ->
      template = Map.fetch!(@templates, key)

      template
      |> Map.take([:key, :name, :description, :highlights, :accounts])
      |> Map.put(:account_count, length(template.accounts))
    end)
  end

  @doc """
  Returns a single template by its key.
  """
  def get_template(key) when is_binary(key) do
    Map.get(@templates, key)
  end

  @doc """
  Returns the account definitions for a template.
  """
  def get_template_accounts(key) when is_binary(key) do
    case get_template(key) do
      nil -> []
      template -> template.accounts
    end
  end

  @doc """
  Applies a template to a tenant, creating accounts with pre-assigned slots.

  ## Options
  - `:skip_existing` - If true, skips accounts where the code already exists (default: true)
  - `:clear_existing_slots` - If true, clears slots from existing accounts first (default: false)

  Returns `{:ok, created_accounts}` or `{:error, reason}`.
  """
  def apply_template(tenant_id, template_key, opts \\ []) when is_binary(template_key) do
    skip_existing = Keyword.get(opts, :skip_existing, true)
    clear_existing_slots = Keyword.get(opts, :clear_existing_slots, false)
    actor = Keyword.get(opts, :actor)

    Logger.info(
      "[COA Templates] apply_template tenant=#{tenant_id} template=#{template_key} " <>
        "skip_existing=#{skip_existing}"
    )

    case get_template(template_key) do
      nil ->
        {:error, :template_not_found}

      template ->
        # Wrap in a transaction so Repo.put_tenant and all Ash.create calls
        # share the same DB connection — required for RLS on finance_accounts.
        result =
          Repo.transaction(fn ->
            Repo.put_tenant(tenant_id)

            if clear_existing_slots do
              clear_slots_for_tenant(tenant_id, actor)
            end

            case create_accounts_from_template(tenant_id, template.accounts, skip_existing, actor) do
              {:ok, accounts} -> accounts
              {:error, reason} -> Repo.rollback(reason)
            end
          end)

        case result do
          {:ok, created} ->
            Logger.info("[COA Templates] success tenant=#{tenant_id} created=#{length(created)}")

          {:error, reason} ->
            Logger.error("[COA Templates] failed tenant=#{tenant_id} reason=#{inspect(reason)}")
        end

        result
    end
  end

  @doc """
  Checks for conflicts between template accounts and existing accounts.

  Returns a list of conflicts with details about the collision:
  - `:code_conflict` - Account with same code exists
  - `:slot_conflict` - Another account already has the slot assigned
  """
  def check_conflicts(tenant_id, template_key) when is_binary(template_key) do
    case get_template(template_key) do
      nil ->
        {:error, :template_not_found}

      template ->
        existing_accounts = fetch_existing_accounts(tenant_id)
        existing_by_code = Map.new(existing_accounts, &{&1.code, &1})
        existing_by_slot = Map.new(existing_accounts, &{&1.slot, &1})

        conflicts = find_template_conflicts(template.accounts, existing_by_code, existing_by_slot)
        {:ok, conflicts}
    end
  end

  defp find_template_conflicts(accounts, existing_by_code, existing_by_slot) do
    Enum.flat_map(accounts, fn account ->
      find_code_conflict(account, existing_by_code) ++
        find_slot_conflict(account, existing_by_slot)
    end)
  end

  defp find_code_conflict(account, existing_by_code) do
    case Map.get(existing_by_code, account.code) do
      nil -> []
      existing -> [{:code_conflict, account.code, existing}]
    end
  end

  defp find_slot_conflict(%{slot: nil}, _existing_by_slot), do: []

  defp find_slot_conflict(account, existing_by_slot) do
    case Map.get(existing_by_slot, account.slot) do
      nil -> []
      existing -> [{:slot_conflict, account.slot, existing}]
    end
  end

  @doc """
  Returns the list of slots required by a template.
  """
  def required_slots(template_key) when is_binary(template_key) do
    case get_template(template_key) do
      nil ->
        []

      template ->
        template.accounts
        |> Enum.map(& &1.slot)
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()
    end
  end

  @doc """
  Returns all valid slot names across all templates.
  """
  def all_slots do
    Account.valid_slots()
  end

  # Private functions

  defp create_accounts_from_template(tenant_id, accounts, skip_existing, actor) do
    existing_accounts =
      if skip_existing do
        fetch_existing_accounts(tenant_id)
      else
        []
      end

    existing_codes = existing_accounts |> Enum.map(& &1.code) |> MapSet.new()

    existing_slots =
      existing_accounts
      |> Enum.reject(&is_nil(&1.slot))
      |> Enum.map(& &1.slot)
      |> MapSet.new()

    to_create =
      Enum.reject(accounts, fn account ->
        MapSet.member?(existing_codes, account.code) or
          (account.slot != nil and MapSet.member?(existing_slots, account.slot))
      end)

    skipped = length(accounts) - length(to_create)

    if skipped > 0 do
      Logger.info(
        "[COA Templates] tenant=#{tenant_id} template_accounts=#{length(accounts)} " <>
          "existing_accounts=#{length(existing_accounts)} skipped=#{skipped} " <>
          "existing_codes=#{inspect(MapSet.to_list(existing_codes))} " <>
          "existing_slots=#{inspect(MapSet.to_list(existing_slots))}"
      )
    end

    results =
      to_create
      |> Enum.map(fn account ->
        create_template_account(tenant_id, account, actor)
      end)

    {created, errors} =
      Enum.reduce(results, {[], []}, fn
        {:ok, account}, {ok_acc, err_acc} -> {[account | ok_acc], err_acc}
        {:error, _} = error, {ok_acc, err_acc} -> {ok_acc, [error | err_acc]}
      end)

    if Enum.empty?(errors) do
      {:ok, Enum.reverse(created)}
    else
      {:error, {:partial_failure, Enum.reverse(errors)}}
    end
  end

  defp create_template_account(tenant_id, account, actor) do
    attrs = %{
      tenant_id: tenant_id,
      source_system: "template",
      source_id: "template_#{account.code}_#{:erlang.unique_integer([:positive])}",
      code: account.code,
      name: account.name,
      type: account.type,
      sub_type: Map.get(account, :sub_type),
      slot: account.slot,
      active: true,
      metadata: %{template_origin: true}
    }

    ash_opts =
      [tenant: tenant_id, return_notifications?: true, actor: actor]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    Account
    |> Ash.Changeset.for_create(:ingest, attrs)
    |> Ash.create(ash_opts)
    |> case do
      {:ok, account, _notifications} -> {:ok, account}
      {:error, error} -> {:error, error}
    end
  end

  defp fetch_existing_accounts(tenant_id) do
    Account
    |> Ash.Query.for_read(:read, %{}, tenant: tenant_id)
    |> Ash.Query.filter(active == true)
    |> Ash.read!()
  rescue
    _ -> []
  end

  defp clear_slots_for_tenant(tenant_id, actor) do
    fetch_existing_accounts(tenant_id)
    |> Enum.filter(&(&1.slot != nil))
    |> Enum.each(fn account ->
      ash_opts =
        [tenant: tenant_id, actor: actor]
        |> Enum.reject(fn {_key, value} -> is_nil(value) end)

      account
      |> Ash.Changeset.for_update(:clear_slot)
      |> Ash.update(ash_opts)
    end)
  end
end
