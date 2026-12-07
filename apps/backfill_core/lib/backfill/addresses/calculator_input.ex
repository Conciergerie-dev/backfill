# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Addresses.CalculatorInput do
  @moduledoc """
  Builds the counterparty address payload consumed by the rule engine and
  `Backfill.Platform.TransactionCalculator`.

  All transaction-form LiveViews and the calculator itself need to hand the
  engine a map shaped like:

      %{
        "billingAddress" => %{...},
        "shippingAddress" => %{...},
        "billTo" => %{...},
        "shipTo" => %{...}  # falls back to billing when absent
      }

  Historically each caller duplicated a `customer_snapshot/1` +
  `calculation_addresses/1` pair that read the (now-deprecated) jsonb columns
  on `finance_customers`. This module replaces all of them by routing through
  `Backfill.Resources.Finance.Address` (single source of truth). Callers pass
  the counterparty tuple and get back a ready-to-splice map.

  ## Fallback

  When the counterparty has no default billing address on file (e.g. a new
  customer the user hasn't finished setting up), callers may pass an
  already-serialized fallback map (usually pulled from a document snapshot)
  via `:fallback_billing` / `:fallback_shipping`. These are emitted verbatim,
  after light key normalization.
  """

  alias Backfill.Resources.Finance.Address

  @type address_map :: %{optional(String.t()) => any()}

  @doc """
  Build the `"addresses"` input map (billTo / shipTo), looking up defaults
  from `finance_addresses`.

  Returns `%{}` when `addressable_id` is nil and no fallback is supplied.
  """
  @spec addresses(
          tenant_id :: String.t() | nil,
          addressable_type :: String.t(),
          addressable_id :: any(),
          opts :: keyword()
        ) :: map()
  def addresses(tenant_id, addressable_type, addressable_id, opts \\ []) do
    {billing, shipping} = lookup_defaults(tenant_id, addressable_type, addressable_id)

    billing_map =
      to_address_map(billing) ||
        normalize_address(Keyword.get(opts, :fallback_billing))

    shipping_map =
      to_address_map(shipping) ||
        normalize_address(Keyword.get(opts, :fallback_shipping)) ||
        billing_map

    cond do
      is_nil(billing_map) and is_nil(shipping_map) -> %{}
      true -> %{"billTo" => billing_map || %{}, "shipTo" => shipping_map || billing_map || %{}}
    end
  end

  @doc """
  Build the counterparty snapshot consumed by the calculator, including the
  billing/shipping address pair resolved from `finance_addresses`.

  `counterparty` is the persisted Customer/Vendor struct — we use it for
  identity fields (id, name, tax_*) but re-fetch address state from
  `finance_addresses`.
  """
  @spec customer_snapshot(
          tenant_id :: String.t() | nil,
          counterparty :: map() | nil,
          opts :: keyword()
        ) :: map() | nil
  def customer_snapshot(_tenant_id, nil, _opts), do: nil

  def customer_snapshot(tenant_id, counterparty, opts) do
    {billing_map, shipping_map} =
      resolved_address_maps(
        tenant_id,
        Keyword.get(opts, :addressable_type, "customer"),
        counterparty.id,
        opts
      )

    certificate = Map.get(counterparty, :tax_exemption_certificate) || %{}
    tax_ids = Map.get(counterparty, :tax_ids) || []
    metadata = Map.get(counterparty, :metadata) || %{}

    %{
      "id" => counterparty.id,
      "name" => Map.get(counterparty, :name),
      "companyName" => Map.get(counterparty, :company_name),
      "taxExempt" => Map.get(counterparty, :tax_exempt, false),
      "taxExemptStatus" => counterparty |> Map.get(:tax_exempt_status, :none) |> to_string(),
      "taxExemptReason" => Map.get(counterparty, :tax_exempt_reason),
      "taxExemptionCertificate" => stringify_keys(certificate),
      "taxIds" => stringify_keys(tax_ids),
      "billingAddress" => billing_map || %{},
      "shippingAddress" => shipping_map || billing_map || %{},
      "metadata" => stringify_keys(metadata)
    }
  end

  @doc """
  Return the default billing `Address` struct (or nil) from a counterparty
  with `:addresses` preloaded. Used for read-only UI previews (e.g. "Bill
  To" sidebar on the invoice form) where the caller has already loaded
  the relationship and just wants the address to hand to
  `<.address_display>`.

  Falls back to the first address whose `address_type` is `:billing` when
  no row is flagged `is_default_billing`. Returns nil when the relation
  isn't loaded or no billing address exists.
  """
  @spec default_billing(map() | nil) :: Address.t() | nil
  def default_billing(nil), do: nil

  def default_billing(%{addresses: addresses}) when is_list(addresses) do
    Enum.find(addresses, &(&1.is_default_billing == true)) ||
      Enum.find(addresses, &(&1.address_type == :billing))
  end

  def default_billing(_), do: nil

  defp lookup_defaults(nil, _type, _id), do: {nil, nil}
  defp lookup_defaults(_tenant_id, _type, nil), do: {nil, nil}

  defp lookup_defaults(tenant_id, addressable_type, addressable_id) do
    billing = fetch_default(tenant_id, addressable_type, addressable_id, :default_billing)
    shipping = fetch_default(tenant_id, addressable_type, addressable_id, :default_shipping)
    {billing, shipping}
  end

  defp resolved_address_maps(tenant_id, addressable_type, addressable_id, opts) do
    {billing, shipping} = lookup_defaults(tenant_id, addressable_type, addressable_id)

    billing_map =
      to_address_map(billing) ||
        normalize_address(Keyword.get(opts, :fallback_billing))

    shipping_map =
      to_address_map(shipping) ||
        normalize_address(Keyword.get(opts, :fallback_shipping)) ||
        billing_map

    {billing_map, shipping_map}
  end

  defp fetch_default(tenant_id, addressable_type, addressable_id, action) do
    query =
      Address
      |> Ash.Query.for_read(action, %{
        addressable_type: addressable_type,
        addressable_id: addressable_id
      })
      |> Ash.Query.limit(1)

    case Ash.read(query, tenant: tenant_id, authorize?: false) do
      {:ok, [addr | _]} -> addr
      _ -> nil
    end
  end

  defp to_address_map(nil), do: nil

  defp to_address_map(%Address{} = addr) do
    addr
    |> Address.to_snapshot()
    |> rename_postal_code()
  end

  defp normalize_address(nil), do: nil
  defp normalize_address(map) when map_size(map) == 0, do: nil

  defp normalize_address(map) when is_map(map) do
    map
    |> stringify_keys()
    |> rename_postal_code()
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end

  defp normalize_address(_), do: nil

  defp rename_postal_code(map) when is_map(map) do
    case Map.pop(map, "postal_code") do
      {nil, m} -> m
      {code, m} -> Map.put(m, "postalCode", code)
    end
  end

  defp stringify_keys(list) when is_list(list), do: Enum.map(list, &stringify_keys/1)

  defp stringify_keys(%{} = map) do
    Map.new(map, fn
      {k, v} when is_atom(k) -> {Atom.to_string(k), stringify_keys(v)}
      {k, v} -> {k, stringify_keys(v)}
    end)
  end

  defp stringify_keys(other), do: other
end
