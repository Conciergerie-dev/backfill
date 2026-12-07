# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Addresses.Snapshot do
  @moduledoc """
  Helpers for capturing counterparty address snapshots onto documents at
  issue time.

  A document that references a customer or vendor freezes the counterparty's
  default billing and shipping addresses into jsonb columns when the document
  is created. Historical rendering then reads the snapshot, so re-rendering
  an old invoice after the customer moves still prints the original address
  (a baseline accounting-audit requirement).

  The canonical source of counterparty addresses is
  `Backfill.Resources.Finance.Address`. This module wraps the default-address
  reads (`:default_billing`, `:default_shipping`) and returns a map of
  attribute overrides suitable for merging onto a document changeset.
  """

  alias Backfill.Resources.Finance.Address

  @doc """
  Build snapshot attributes for a document.

  Returns a map of `%{billing_address:, shipping_address:, billing_state:,
  billing_country_code:}` suitable for `Ash.Changeset.change_attributes/2`.
  Keys are omitted when the corresponding default address doesn't exist.

  Returns an empty map when `addressable_id` is nil — callers can safely
  merge the result unconditionally.

  `addressable_type` must be `"customer"` or `"vendor"` to match the
  polymorphic `finance_addresses.addressable_type` column.
  """
  @spec attrs_for(
          tenant_id :: String.t(),
          addressable_type :: String.t(),
          addressable_id :: any()
        ) ::
          map()
  def attrs_for(_tenant_id, _type, nil), do: %{}

  def attrs_for(tenant_id, addressable_type, addressable_id)
      when is_binary(tenant_id) and is_binary(addressable_type) do
    billing = fetch_default(tenant_id, addressable_type, addressable_id, :default_billing)
    shipping = fetch_default(tenant_id, addressable_type, addressable_id, :default_shipping)

    %{}
    |> put_if(:billing_address, billing && Address.to_snapshot(billing))
    |> put_if(:shipping_address, shipping && Address.to_snapshot(shipping))
    |> put_if(:billing_state, billing && billing.state)
    |> put_if(:billing_country_code, billing && billing.country_code)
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

  defp put_if(map, _key, nil), do: map
  defp put_if(map, _key, ""), do: map
  defp put_if(map, key, value), do: Map.put(map, key, value)
end
