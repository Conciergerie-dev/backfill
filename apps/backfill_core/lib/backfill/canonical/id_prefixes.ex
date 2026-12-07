# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.IDPrefixes do
  @moduledoc """
  Manages canonical ID prefixes and generation.

  Canonical IDs use type-specific prefixes to make them easily identifiable
  and prevent mixing different object types. IDs are deterministically generated
  by hashing the source_id and connection_id together.

  ## Prefix Conventions

  - Customer: `cus_`
  - Vendor: `vnd_`
  - Invoice: `inv_`
  - Product: `prd_`
  - And many more...

  ## ID Generation

  IDs are generated deterministically using SHA256 hashing of the source_id
  and connection_id. This ensures the same source object always maps to the
  same canonical ID.

      generate_id("stripe_cus_123", "conn-uuid-456", :customer)
      # => "cus_a1b2c3d4e5f6g7h8i9j0k1l2"

  ## Important

  - IDs are stable and opaque - NO strip_prefix/1 function
  - Transformers MUST set both `id` (prefixed) and `source_id` (raw) together
  - Reference fields (customer_id, invoice_id) stay suffixed and use canonical IDs
  """

  @prefixes %{
    customer: "cus_",
    vendor: "vnd_",
    invoice: "inv_",
    sales_order: "so_",
    sales_receipt: "sr_",
    credit_memo: "cm_",
    payment: "pmt_",
    refund_receipt: "ref_",
    vendor_bill: "bill_",
    vendor_credit: "vc_",
    bill_payment: "bp_",
    purchase_order: "po_",
    quote: "qt_",
    product: "prd_",
    account: "acct_",
    deposit: "dep_",
    # Stripe-specific keep native prefixes
    stripe_contribution: "clm_",
    stripe_fee: "fee_",
    stripe_topup: "tu_",
    stripe_payout_reversal: "prv_",
    stripe_reserve_transaction: "rsv_",
    stripe_adjustment: "adj_"
  }

  @doc """
  Gets the prefix for a given object type.

  ## Examples

      iex> get_prefix(:customer)
      "cus_"

      iex> get_prefix(:invoice)
      "inv_"

      iex> get_prefix(:invalid)
      nil
  """
  def get_prefix(object_type) when is_atom(object_type) do
    Map.get(@prefixes, object_type)
  end

  @doc """
  Generates a deterministic canonical ID by hashing source_id + connection_id.

  The ID is stable - the same source_id and connection_id will always produce
  the same canonical ID. This is critical for idempotency.

  ## Parameters

  - `source_id` - The raw ID from the source system (e.g., "cus_123" from Stripe)
  - `connection_id` - The UUID of the connection
  - `object_type` - The type of object (e.g., :customer, :invoice)

  ## Examples

      iex> generate_id("cus_123", "550e8400-e29b-41d4-a716-446655440000", :customer)
      "cus_a1b2c3d4e5f6789012345678"

  ## Implementation

  Uses SHA256 hash of "source_id:connection_id", takes first 24 hex characters,
  and prepends the object type prefix.
  """
  def generate_id(source_id, connection_id, object_type) when is_atom(object_type) do
    prefix = get_prefix(object_type)

    unless prefix do
      raise ArgumentError,
            "Unknown object type: #{inspect(object_type)}. Must be one of: #{inspect(Map.keys(@prefixes))}"
    end

    # Deterministic hash of source_id + connection_id for stable IDs
    hash =
      :crypto.hash(:sha256, "#{source_id}:#{connection_id}")
      |> Base.encode16(case: :lower)
      |> String.slice(0, 24)

    "#{prefix}#{hash}"
  end

  @doc """
  Adds a prefix to an ID if it doesn't already have one.

  This is a convenience function for cases where the ID might already be prefixed.
  If the ID already starts with the correct prefix, it's returned as-is.

  ## Examples

      iex> add_prefix("123", :customer)
      "cus_123"

      iex> add_prefix("cus_123", :customer)
      "cus_123"
  """
  def add_prefix(id, object_type) when is_binary(id) and is_atom(object_type) do
    prefix = get_prefix(object_type)

    unless prefix do
      raise ArgumentError, "Unknown object type: #{inspect(object_type)}"
    end

    if String.starts_with?(id, prefix) do
      id
    else
      "#{prefix}#{id}"
    end
  end

  @doc """
  Validates that an ID has the correct prefix for its object type.

  ## Examples

      iex> validate_id("cus_abc123", :customer)
      true

      iex> validate_id("inv_xyz789", :customer)
      false

      iex> validate_id("no_prefix", :customer)
      false
  """
  def validate_id(id, object_type) when is_binary(id) and is_atom(object_type) do
    prefix = get_prefix(object_type)
    prefix && String.starts_with?(id, prefix)
  end

  @doc """
  Lists all supported object types.

  ## Examples

      iex> object_types()
      [:customer, :vendor, :invoice, ...]
  """
  def object_types do
    Map.keys(@prefixes)
  end

  @doc """
  Lists all defined prefixes.

  ## Examples

      iex> prefixes()
      %{customer: "cus_", vendor: "vnd_", ...}
  """
  def prefixes do
    @prefixes
  end
end
