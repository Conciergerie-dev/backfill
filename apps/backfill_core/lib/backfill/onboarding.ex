# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Onboarding do
  @moduledoc """
  Context for managing the user onboarding flow.

  Provides functions to track and advance through the onboarding wizard,
  as well as helpers for determining if onboarding is needed.
  """

  require Ash.Query
  require Logger

  alias Backfill.Resources.Tenant
  alias Backfill.Domains.Platform
  alias Backfill.COA.Templates

  # Steps for the onboarding wizard (company info collected at signup)
  @steps [:welcome, :coa, :bank, :complete]
  @business_types [:llc, :sole_proprietor, :s_corp, :c_corp, :partnership, :other]
  @industries [
    "Technology / SaaS",
    "E-commerce / Retail",
    "Professional Services",
    "Marketing / Agency",
    "Construction",
    "Real Estate",
    "Healthcare",
    "Food & Beverage",
    "Manufacturing",
    "Other"
  ]

  @doc """
  Returns the ordered list of onboarding steps.
  """
  def steps, do: @steps

  @doc """
  Returns the list of available business types.
  """
  def business_types, do: @business_types

  @doc """
  Returns display labels for business types.
  """
  def business_type_label(:llc), do: "LLC"
  def business_type_label(:sole_proprietor), do: "Sole Proprietor"
  def business_type_label(:s_corp), do: "S-Corp"
  def business_type_label(:c_corp), do: "C-Corp"
  def business_type_label(:partnership), do: "Partnership"
  def business_type_label(:other), do: "Other"

  @doc """
  Returns the list of available industries.
  """
  def industries, do: @industries

  @doc """
  Checks if a tenant needs to complete onboarding.
  """
  def needs_onboarding?(nil), do: false

  def needs_onboarding?(%Tenant{} = tenant) do
    is_nil(tenant.onboarding_completed_at)
  end

  @doc """
  Gets the current step index (0-based) for a tenant.
  """
  def current_step_index(%Tenant{onboarding_step: step}) do
    Enum.find_index(@steps, &(&1 == step)) || 0
  end

  @doc """
  Gets the next step after the current one.
  """
  def next_step(:agent), do: :complete

  def next_step(current_step) when is_atom(current_step) do
    current_index = Enum.find_index(@steps, &(&1 == current_step)) || 0
    Enum.at(@steps, current_index + 1, :complete)
  end

  @doc """
  Gets the previous step.
  """
  def previous_step(current_step) when is_atom(current_step) do
    current_index = Enum.find_index(@steps, &(&1 == current_step)) || 0

    if current_index > 0 do
      Enum.at(@steps, current_index - 1)
    else
      :welcome
    end
  end

  @doc """
  Gets the total number of steps (excluding complete).
  """
  def total_steps, do: length(@steps) - 1

  @doc """
  Gets progress as a percentage (0-100).
  """
  def progress_percentage(%Tenant{} = tenant) do
    current = current_step_index(tenant)
    total = total_steps()
    round(current / total * 100)
  end

  @doc """
  Advances a tenant to the next onboarding step.
  """
  def advance_step(%Tenant{} = tenant, opts \\ []) do
    next = next_step(tenant.onboarding_step)
    update_step(tenant, next, opts)
  end

  @doc """
  Updates a tenant's onboarding step.
  """
  def update_step(%Tenant{} = tenant, step, opts \\ []) when step in @steps do
    attrs = %{onboarding_step: step}

    attrs =
      if step == :complete do
        Map.put(attrs, :onboarding_completed_at, DateTime.utc_now())
      else
        attrs
      end

    Platform.update_tenant(tenant, attrs, ash_opts(tenant, opts))
  end

  @doc """
  Updates company information during onboarding step 2.
  """
  def update_company_info(%Tenant{} = tenant, attrs, opts \\ []) do
    normalized_attrs =
      attrs
      |> Enum.into(%{})
      |> normalize_company_attrs()

    Platform.update_tenant(tenant, normalized_attrs, ash_opts(tenant, opts))
  end

  @doc """
  Saves COA template selection during onboarding step 3.
  """
  def save_coa_selection(%Tenant{} = tenant, template_key, opts \\ [])
      when is_binary(template_key) do
    template_atom = String.to_existing_atom(template_key)

    with {:ok, tenant} <-
           Platform.update_tenant(tenant, %{coa_template: template_atom}, ash_opts(tenant, opts)),
         {:ok, _accounts} <- Templates.apply_template(tenant.id, template_key, opts) do
      {:ok, tenant}
    else
      {:error, reason} = error ->
        Logger.error(
          "[Onboarding] Failed to apply COA template #{template_key} for tenant #{tenant.id}: #{inspect(reason)}"
        )

        error
    end
  rescue
    ArgumentError ->
      {:error, :invalid_template}
  end

  @doc """
  Marks bank connection as skipped during onboarding step 4.
  """
  def skip_bank_connection(%Tenant{} = tenant, opts \\ []) do
    Platform.update_tenant(tenant, %{bank_connection_skipped: true}, ash_opts(tenant, opts))
  end

  @doc """
  Marks opening balances as skipped during onboarding step 5.
  """
  def skip_opening_balances(%Tenant{} = tenant, opts \\ []) do
    Platform.update_tenant(tenant, %{opening_balances_skipped: true}, ash_opts(tenant, opts))
  end

  @doc """
  Completes the onboarding flow.
  """
  def complete_onboarding(%Tenant{} = tenant, opts \\ []) do
    update_step(tenant, :complete, opts)
  end

  defp ash_opts(%Tenant{id: tenant_id}, opts) do
    [tenant: tenant_id, actor: Keyword.get(opts, :actor)]
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
  end

  @doc """
  Gets a summary of completed onboarding items.
  """
  def onboarding_summary(%Tenant{} = tenant) do
    %{
      company_configured: not is_nil(tenant.name) and not is_nil(tenant.industry),
      coa_configured: not is_nil(tenant.coa_template),
      bank_connected: not tenant.bank_connection_skipped and connected_bank_accounts?(tenant),
      bank_skipped: tenant.bank_connection_skipped,
      opening_balances_entered: not tenant.opening_balances_skipped,
      opening_balances_skipped: tenant.opening_balances_skipped
    }
  end

  @doc """
  Suggests the next action after onboarding based on setup.
  """
  def suggested_next_action(%Tenant{} = tenant) do
    summary = onboarding_summary(tenant)

    cond do
      summary.bank_skipped ->
        {:connect_bank, "Connect your bank to start importing transactions"}

      not summary.bank_connected ->
        {:connect_bank, "Connect your bank to start importing transactions"}

      summary.bank_connected ->
        {:view_transactions, "View your imported transactions"}

      true ->
        {:create_invoice, "Create your first invoice"}
    end
  end

  @doc """
  Suggests a COA template based on industry and business type.
  """
  def suggest_coa_template(industry, _business_type) when is_binary(industry) do
    industry_lower = String.downcase(industry)

    cond do
      String.contains?(industry_lower, "saas") or String.contains?(industry_lower, "software") or
          String.contains?(industry_lower, "technology") ->
        "saas"

      String.contains?(industry_lower, "ecommerce") or String.contains?(industry_lower, "retail") or
          String.contains?(industry_lower, "commerce") ->
        "ecommerce"

      String.contains?(industry_lower, "marketplace") or
          String.contains?(industry_lower, "platform") ->
        "marketplace"

      true ->
        "services"
    end
  end

  def suggest_coa_template(_, _), do: "services"

  @doc """
  Gets the explanation for why a template was recommended.
  """
  def template_explanation("saas", industry) do
    "Based on your #{industry} business, we recommend the SaaS template. It's designed for subscription-based revenue with accounts for recurring billing, Stripe integration, and common SaaS expenses."
  end

  def template_explanation("ecommerce", industry) do
    "Based on your #{industry} business, we recommend the E-commerce template. It includes inventory tracking, cost of goods sold, and accounts optimized for product sales."
  end

  def template_explanation("marketplace", industry) do
    "Based on your #{industry} business, we recommend the Marketplace template. It's designed for platforms that handle seller payables and commission-based revenue."
  end

  def template_explanation("services", industry) do
    "Based on your #{industry} business, we recommend the Services template. It's designed for professional services with accounts for client billing, vendor payments, and common business expenses."
  end

  def template_explanation(_, _) do
    "We've selected a template that should work well for your business. You can customize it after setup."
  end

  # Private functions

  defp normalize_company_attrs(attrs) do
    attrs
    |> maybe_convert_business_type()
    |> Map.take([:name, :industry, :business_type, :fiscal_year_start_month, :country])
  end

  defp maybe_convert_business_type(%{"business_type" => type} = attrs) when is_binary(type) do
    attrs
    |> Map.delete("business_type")
    |> Map.put(:business_type, String.to_existing_atom(type))
  rescue
    ArgumentError -> Map.delete(attrs, "business_type")
  end

  defp maybe_convert_business_type(%{business_type: type} = attrs) when is_binary(type) do
    Map.put(attrs, :business_type, String.to_existing_atom(type))
  rescue
    ArgumentError -> Map.delete(attrs, :business_type)
  end

  defp maybe_convert_business_type(attrs), do: attrs

  defp connected_bank_accounts?(%Tenant{id: tenant_id}) do
    # Check if tenant has any connected bank accounts
    alias Backfill.Resources.Finance.BankAccount

    BankAccount
    |> Ash.Query.for_read(:read, %{}, tenant: tenant_id)
    |> Ash.Query.filter(status == :active)
    |> Ash.read!()
    |> Enum.any?()
  rescue
    _ -> false
  end
end
