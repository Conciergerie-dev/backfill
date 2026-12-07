# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.Templates do
  @moduledoc """
  Static policy templates for common accounting scenarios.

  These templates serve as starting points for tenants to create their own
  custom policies.
  """

  @doc """
  Returns all available policy templates.
  """
  def list_templates do
    [
      # SaaS Templates
      %{
        template_key: "saas_revenue_recognition",
        name: "SaaS Revenue Recognition",
        description:
          "Recognizes subscription revenue over the subscription period. Handles monthly, annual, and multi-year contracts with automatic deferrals.",
        category: "saas",
        policy_type: "template",
        is_template: true,
        status: "active",
        policy_config: %{
          recognition_method: "straight_line",
          supports_proration: true,
          handles_upgrades: true,
          handles_downgrades: true
        }
      },
      %{
        template_key: "saas_usage_based_billing",
        name: "Usage-Based Billing",
        description:
          "Recognizes revenue for usage-based charges immediately upon invoice. Suitable for metered billing, API calls, or consumption-based pricing.",
        category: "saas",
        policy_type: "template",
        is_template: true,
        status: "active",
        policy_config: %{
          recognition_trigger: "invoice",
          supports_arrears: true
        }
      },

      # E-commerce Templates
      %{
        template_key: "ecommerce_point_of_sale",
        name: "Point of Sale Recognition",
        description:
          "Recognizes revenue immediately upon successful payment. Standard for physical and digital goods with immediate delivery.",
        category: "ecommerce",
        policy_type: "template",
        is_template: true,
        status: "active",
        policy_config: %{
          recognition_trigger: "payment_success",
          handles_refunds: true,
          handles_chargebacks: true
        }
      },
      %{
        template_key: "ecommerce_marketplace",
        name: "Marketplace Commission",
        description:
          "Recognizes marketplace commission as net revenue. Handles platform fees, seller payouts, and multi-party transactions.",
        category: "ecommerce",
        policy_type: "template",
        is_template: true,
        status: "active",
        policy_config: %{
          revenue_type: "net",
          handles_seller_payouts: true,
          # Configurable per implementation
          commission_percentage: nil
        }
      },

      # Fintech Templates
      %{
        template_key: "fintech_payment_processing",
        name: "Payment Processing Fees",
        description:
          "Recognizes payment processing fees as revenue. Handles interchange fees, processing fees, and chargebacks.",
        category: "fintech",
        policy_type: "template",
        is_template: true,
        status: "active",
        policy_config: %{
          recognition_trigger: "settlement",
          includes_interchange: true,
          handles_refunds: true
        }
      },
      %{
        template_key: "fintech_lending_interest",
        name: "Lending Interest Income",
        description:
          "Accrues interest income over the loan period. Supports various amortization methods and handles prepayments.",
        category: "fintech",
        policy_type: "template",
        is_template: true,
        status: "active",
        policy_config: %{
          accrual_method: "effective_interest",
          handles_prepayments: true,
          handles_defaults: true
        }
      },

      # Marketplace Templates
      %{
        template_key: "marketplace_two_sided",
        name: "Two-Sided Marketplace",
        description:
          "Handles revenue from both buyers and sellers. Manages platform fees, seller commissions, and buyer surcharges.",
        category: "marketplace",
        policy_type: "template",
        is_template: true,
        status: "active",
        policy_config: %{
          buyer_fees: true,
          seller_fees: true,
          net_revenue_model: true
        }
      },
      %{
        template_key: "marketplace_subscription_plus_commission",
        name: "Subscription + Commission Hybrid",
        description:
          "Combines subscription revenue from sellers with transaction-based commissions. Common for SaaS marketplaces.",
        category: "marketplace",
        policy_type: "template",
        is_template: true,
        status: "active",
        policy_config: %{
          subscription_component: true,
          commission_component: true,
          deferred_revenue: true
        }
      },

      # Custom/General Templates
      %{
        template_key: "general_one_time_sale",
        name: "One-Time Sale",
        description:
          "Simple revenue recognition for one-time sales. Recognizes revenue immediately upon payment.",
        category: "custom",
        policy_type: "template",
        is_template: true,
        status: "active",
        policy_config: %{
          recognition_trigger: "payment",
          simple_model: true
        }
      },
      %{
        template_key: "general_prepaid_services",
        name: "Prepaid Services",
        description:
          "Defers prepaid services and recognizes revenue as services are delivered. Suitable for consulting, support contracts, or prepaid credits.",
        category: "custom",
        policy_type: "template",
        is_template: true,
        status: "active",
        policy_config: %{
          deferral_required: true,
          recognition_method: "service_delivery",
          supports_milestones: true
        }
      }
    ]
  end

  @doc """
  Returns templates filtered by category.
  """
  def list_by_category(category) do
    list_templates()
    |> Enum.filter(&(&1.category == category))
  end

  @doc """
  Returns a single template by its key.
  """
  def get_template(template_key) do
    list_templates()
    |> Enum.find(&(&1.template_key == template_key))
  end

  @doc """
  Returns count of templates by category.
  """
  def count_by_category do
    list_templates()
    |> Enum.group_by(& &1.category)
    |> Enum.map(fn {category, templates} -> {category, length(templates)} end)
    |> Map.new()
  end
end
