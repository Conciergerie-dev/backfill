# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Tenant do
  @moduledoc """
  Ash resource representing a tenant (company) in the multi-tenant system.

  Tenants are the top-level isolation boundary. Each tenant has their own data,
  connections, policies, and configurations.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Platform,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  postgres do
    table("tenants")
    repo(Backfill.Repo)
  end

  attributes do
    uuid_primary_key(:id, writable?: true)
    attribute(:name, :string, allow_nil?: false)

    attribute :slug, :string do
      allow_nil?(false)
      constraints(match: ~r/^[a-z0-9-]+$/)
    end

    # Legacy organization identifier retained for existing tenant records.
    attribute(:stytch_organization_id, :string)

    attribute :posting_mode, :atom do
      constraints(one_of: [:auto_post, :require_approval])
      default(:auto_post)
    end

    attribute :approval_settings, :map do
      default(%{})
    end

    attribute :nav_visibility, :map do
      default(%{})
    end

    attribute :dashboard_config, :map do
      default(%{})
    end

    attribute :timezone, :string do
      default("America/New_York")
      allow_nil?(false)
    end

    # Fork: whether the company deducts VAT (`Backfill.Vat.Deduction`).
    attribute :vat_settings, :map do
      default(%{})
      allow_nil?(false)
    end

    # Fork: what `Backfill.Finance.QontoAutomation` validates alone, and since when.
    attribute :automation_settings, :map do
      default(%{})
      allow_nil?(false)
    end

    attribute :digest_settings, :map do
      default(%{"daily_enabled" => true, "weekly_enabled" => true})
      allow_nil?(false)
    end

    # Fiscal year configuration (1 = January, 12 = December)
    attribute :fiscal_year_start_month, :integer do
      constraints(min: 1, max: 12)
      default(1)
    end

    attribute(:books_closed_through, :date)
    attribute(:closing_date_password_hash, :string, sensitive?: true)

    attribute :closing_date_enforcement, :atom do
      constraints(one_of: [:password, :hard_block])
      default(:password)
      allow_nil?(false)
    end

    # Onboarding fields
    attribute(:onboarding_completed_at, :utc_datetime_usec)
    # Note: :company step removed - company info now collected at signup
    attribute :onboarding_step, :atom do
      constraints(one_of: [:welcome, :coa, :bank, :balances, :agent, :complete])
      default(:welcome)
    end

    attribute(:industry, :string)

    attribute :business_type, :atom do
      constraints(one_of: [:llc, :sole_proprietor, :s_corp, :c_corp, :partnership, :other])
    end

    attribute(:country, :string, default: "US")

    attribute :functional_currency, :string do
      description("Currency in which the tenant's general ledger balances")
      default("USD")
      allow_nil?(false)
    end

    attribute :currency_capability, :atom do
      description("Server-controlled level of support for foreign-currency transactions")

      constraints(
        one_of: [:single_currency, :foreign_documents, :foreign_posting, :multi_currency]
      )

      default(:single_currency)
      allow_nil?(false)
      writable?(false)
    end

    attribute :coa_template, :atom do
      constraints(one_of: [:saas, :ecommerce, :services, :marketplace, :custom, :manual])
    end

    attribute(:bank_connection_skipped, :boolean, default: false)
    attribute(:opening_balances_skipped, :boolean, default: false)

    # Contact info
    attribute(:email, :string)
    attribute(:phone, :string)
    attribute(:website, :string)

    # Business address (embedded JSONB)
    attribute(:address, Backfill.Types.Address)

    # Legal info
    attribute(:legal_name, :string)
    attribute(:encrypted_tax_id, Backfill.Types.Secret, sensitive?: true)
    attribute(:legal_address, Backfill.Types.Address)
    attribute(:legal_address_same_as_business, :boolean, default: true)

    # Dimension tracking settings (class/location per-transaction vs per-line)
    attribute :dimension_settings, :map do
      default(%{})
    end

    # Draft transaction calculation provider preferences and conflict behavior
    attribute :calculation_settings, :map do
      default(%{})
      allow_nil?(false)
    end

    # In-app AI chat
    attribute(:assistant_enabled, :boolean, default: false)

    timestamps(type: :utc_datetime_usec)
  end

  identities do
    identity(:id, [:id])
    identity(:tenant_slug, [:slug])
    identity(:stytch_org, [:stytch_organization_id])
  end

  relationships do
    has_many(:finance_invoices, Backfill.Resources.Finance.Invoice)
    has_many(:journal_entries, Backfill.Resources.Finance.JournalEntry)
  end

  policies do
    policy action(:update_admin_settings) do
      authorize_if({Backfill.Checks.HasPermission, permission: "admin:write"})
    end

    policy action(:update_functional_currency) do
      authorize_if({Backfill.Checks.HasPermission, permission: "admin:write"})
    end

    policy action(:transition_currency_capability) do
      authorize_if({Backfill.Checks.HasPermission, permission: "admin:write"})
    end
  end

  actions do
    defaults([:read, :destroy])

    read :by_slug do
      argument(:slug, :string, allow_nil?: false)
      filter(expr(slug == ^arg(:slug)))
    end

    create :create do
      primary?(true)

      accept([
        :id,
        :name,
        :slug,
        :stytch_organization_id,
        :posting_mode,
        :approval_settings,
        :nav_visibility,
        :dashboard_config,
        :timezone,
        :digest_settings,
        :fiscal_year_start_month,
        :onboarding_step,
        :industry,
        :business_type,
        :country,
        :functional_currency,
        :coa_template,
        :bank_connection_skipped,
        :opening_balances_skipped,
        # Contact info
        :email,
        :phone,
        :website,
        :address,
        # Legal info
        :legal_name,
        :encrypted_tax_id,
        :legal_address,
        :legal_address_same_as_business,
        # Dimensions
        :dimension_settings,
        # Calculation providers
        :calculation_settings
      ])

      change({Backfill.Money.Changes.NormalizeCurrencyFields, fields: [:functional_currency]})
    end

    update :update do
      accept([
        :name,
        :slug,
        :fiscal_year_start_month,
        :onboarding_step,
        :onboarding_completed_at,
        :industry,
        :business_type,
        :country,
        :coa_template,
        :bank_connection_skipped,
        :opening_balances_skipped,
        # Contact info
        :email,
        :phone,
        :website,
        :address,
        # Legal info
        :legal_name,
        :encrypted_tax_id,
        :legal_address,
        :legal_address_same_as_business,
        # Dimensions
        :dimension_settings,
        # Calculation providers
        :calculation_settings
      ])
    end

    update :update_admin_settings do
      accept([
        :assistant_enabled,
        :posting_mode,
        :approval_settings,
        :nav_visibility,
        :dashboard_config,
        :timezone,
        :digest_settings,
        :vat_settings,
        :automation_settings,
        :fiscal_year_start_month
      ])
    end

    update :update_functional_currency do
      require_atomic?(false)
      accept([:functional_currency])
      change({Backfill.Money.Changes.NormalizeCurrencyFields, fields: [:functional_currency]})
      change(Backfill.Tenants.Changes.LockFunctionalCurrency)
    end

    update :transition_currency_capability do
      description("Set server-controlled currency capability after data-health validation")
      accept([])

      argument :currency_capability, :atom do
        allow_nil?(false)

        constraints(
          one_of: [:single_currency, :foreign_documents, :foreign_posting, :multi_currency]
        )
      end

      change(set_attribute(:currency_capability, arg(:currency_capability)))
    end

    update :set_closing_date do
      description("Set or change the books-closed-through date and enforcement mode")
      accept([:books_closed_through, :closing_date_enforcement])
    end

    update :set_closing_date_password do
      description("Set or replace the closing-date password")
      require_atomic?(false)
      argument(:password, :string, allow_nil?: false, sensitive?: true)
      accept([])
      change(Backfill.Tenants.Changes.HashClosingPassword)
    end

    update :clear_closing_date_password do
      description("Clear the closing-date password")
      accept([])
      change(set_attribute(:closing_date_password_hash, nil))
    end

    update :complete_onboarding do
      accept([])
      change(set_attribute(:onboarding_step, :complete))
      change(set_attribute(:onboarding_completed_at, &DateTime.utc_now/0))
    end

    update :advance_onboarding_step do
      argument(:step, :atom, allow_nil?: false)
      change(set_attribute(:onboarding_step, arg(:step)))
    end
  end
end
