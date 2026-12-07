# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Dashboard.SetupChecklist do
  @moduledoc """
  Computes setup checklist state by querying real data.

  Uses raw Ecto queries (same pattern as DashboardData) to avoid
  Ash authorization concerns on resources with authorizers.
  """

  import Ecto.Query

  alias Backfill.Repo
  alias Backfill.Resources.Tenant

  alias Backfill.Resources.Finance.{
    Account,
    BankAccount
  }

  defmodule ChecklistItem do
    @moduledoc false
    defstruct [:key, :title, :description, :link, :completed]
  end

  defmodule Result do
    @moduledoc false
    defstruct [:items, :completed_count, :total_count]
  end

  @required_slots ~w(ar ap revenue cash bank expense)

  @doc """
  Computes all checklist items for the given tenant.
  Returns a `%Result{}` with items and counts.
  """
  def compute(%Tenant{} = tenant) do
    counts = fetch_all_counts(tenant.id)

    items = [
      check_company_profile(tenant),
      check_chart_of_accounts(counts),
      check_account_slots(counts),
      check_bank_account(counts),
      check_credit_card(counts),
      check_customers(counts),
      check_items(counts),
      check_first_invoice(counts)
    ]

    completed_count = Enum.count(items, & &1.completed)

    %Result{
      items: items,
      completed_count: completed_count,
      total_count: length(items)
    }
  end

  # Fetch all counts needed by checklist in 2 queries instead of 9
  defp fetch_all_counts(tenant_id) do
    # Query 1: Account + BankAccount counts
    account_counts =
      from(a in Account,
        where: a.tenant_id == ^tenant_id,
        select: %{
          active_accounts: count(fragment("CASE WHEN ? THEN 1 END", a.active)),
          filled_slots:
            fragment(
              "COUNT(DISTINCT CASE WHEN ? AND ? = ANY(?) THEN ? END)",
              a.active,
              a.slot,
              ^@required_slots,
              a.slot
            ),
          gl_bank: count(fragment("CASE WHEN ? AND ? = 'bank' THEN 1 END", a.active, a.sub_type)),
          gl_cc:
            count(fragment("CASE WHEN ? AND ? = 'credit_card' THEN 1 END", a.active, a.sub_type))
        }
      )
      |> Repo.one()

    bank_counts =
      from(ba in BankAccount,
        where: ba.tenant_id == ^tenant_id and ba.status == :active,
        select: %{
          bank: count(fragment("CASE WHEN ? != 'credit_card' THEN 1 END", ba.account_type)),
          cc: count(fragment("CASE WHEN ? = 'credit_card' THEN 1 END", ba.account_type))
        }
      )
      |> Repo.one()

    # Query 2: Customer + Item + Invoice counts (single raw SQL query)
    %{rows: [[customer_count, item_count, invoice_count]]} =
      Repo.query!(
        """
        SELECT
          (SELECT count(*) FROM finance_customers WHERE tenant_id = $1),
          (SELECT count(*) FROM finance_items WHERE tenant_id = $1 AND active = true),
          (SELECT count(*) FROM finance_invoices WHERE tenant_id = $1)
        """,
        [Ecto.UUID.dump!(tenant_id)]
      )

    %{
      active_accounts: account_counts.active_accounts,
      filled_slots: account_counts.filled_slots,
      gl_bank: account_counts.gl_bank,
      gl_cc: account_counts.gl_cc,
      bank_accounts: bank_counts.bank,
      cc_accounts: bank_counts.cc,
      customers: customer_count,
      items: item_count,
      invoices: invoice_count
    }
  end

  defp check_company_profile(%Tenant{} = tenant) do
    has_name = is_binary(tenant.name) and tenant.name != ""
    has_email = is_binary(tenant.email) and tenant.email != ""

    %ChecklistItem{
      key: :company_profile,
      title: "Complete company profile",
      description: "Add your company name and contact email",
      link: "/settings",
      completed: has_name and has_email
    }
  end

  defp check_chart_of_accounts(counts) do
    %ChecklistItem{
      key: :chart_of_accounts,
      title: "Set up chart of accounts",
      description: "Create GL accounts to categorize transactions",
      link: "/ledger/accounts",
      completed: counts.active_accounts > 0
    }
  end

  defp check_account_slots(counts) do
    %ChecklistItem{
      key: :account_slots,
      title: "Assign account slots",
      description: "Designate accounts for AR, AP, revenue, cash, bank, and expenses",
      link: "/ledger/accounts",
      completed: counts.filled_slots >= length(@required_slots)
    }
  end

  defp check_bank_account(counts) do
    %ChecklistItem{
      key: :bank_account,
      title: "Connect a bank account",
      description: "Link your checking or savings account",
      link: "/banking",
      completed: counts.bank_accounts > 0 or counts.gl_bank > 0
    }
  end

  defp check_credit_card(counts) do
    %ChecklistItem{
      key: :credit_card,
      title: "Connect a credit card",
      description: "Link your business credit card for expense tracking",
      link: "/banking",
      completed: counts.cc_accounts > 0 or counts.gl_cc > 0
    }
  end

  defp check_customers(counts) do
    %ChecklistItem{
      key: :customers,
      title: "Import or create customers",
      description: "Add your customers to start invoicing",
      link: "/customers",
      completed: counts.customers > 0
    }
  end

  defp check_items(counts) do
    %ChecklistItem{
      key: :items,
      title: "Set up products/items",
      description: "Define the products or services you sell",
      link: "/items",
      completed: counts.items > 0
    }
  end

  defp check_first_invoice(counts) do
    %ChecklistItem{
      key: :first_invoice,
      title: "Create your first invoice",
      description: "Send an invoice to get paid",
      link: "/invoices/new",
      completed: counts.invoices > 0
    }
  end
end
