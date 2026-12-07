# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Customer do
  @moduledoc """
  Canonical representation for customers, capturing identity, contact info,
  and billing details.

  Uses the Entity protocol for shared entity behavior.
  """

  use Backfill.Canonical.Behaviors.Entity

  alias Backfill.Canonical.Behaviors.Entity
  alias Backfill.Canonical.Document, as: CanonicalDoc
  alias Backfill.Canonical.Shared.{Address, Contact}

  defstruct [
    # Identity fields
    :id,
    :source_id,
    :source_system,
    :connection_id,

    # Core fields
    :name,
    :company_name,
    :email,
    :phone,
    :currency,
    :entity_type,
    :description,
    :credit_limit,
    :sales_rep_id,
    :price_level_id,
    :category_ids,

    # Relationships
    :parent_id,
    :subsidiary_of_id,
    :payment_terms,

    # Address and contact info
    :billing_address,
    :shipping_address,
    :contacts,

    # Tax information
    :tax_ids,
    :tax_exempt_status,
    :tax_exempt_reason,
    :tax_exemption_certificate,
    tax_exempt: false,
    dimensions: %{},
    metadata: %{}
  ]

  @type t :: %__MODULE__{
          id: String.t() | nil,
          source_id: String.t() | nil,
          source_system: String.t() | nil,
          connection_id: String.t() | nil,
          name: String.t() | nil,
          company_name: String.t() | nil,
          email: String.t() | nil,
          phone: String.t() | nil,
          currency: String.t() | nil,
          entity_type: :individual | :company | nil,
          description: String.t() | nil,
          credit_limit: Decimal.t() | nil,
          sales_rep_id: String.t() | nil,
          price_level_id: String.t() | nil,
          category_ids: [String.t()],
          parent_id: String.t() | nil,
          subsidiary_of_id: String.t() | nil,
          payment_terms: String.t() | nil,
          billing_address: Address.t() | nil,
          shipping_address: Address.t() | nil,
          contacts: [Contact.t()],
          tax_ids: [String.t()],
          tax_exempt: boolean(),
          tax_exempt_status: String.t() | nil,
          tax_exempt_reason: String.t() | nil,
          tax_exemption_certificate: map() | nil,
          dimensions: map(),
          metadata: map()
        }

  @impl Entity
  def entity_id(%__MODULE__{id: id}), do: id

  @impl Entity
  def entity_type, do: :customer

  @doc """
  Transforms a validated payload into the canonical customer representation.

  Uses Entity protocol normalization helpers for addresses, contacts, and tax IDs.
  """
  def from_payload(payload) do
    %__MODULE__{
      id: Map.get(payload, :id) || Map.get(payload, :customer_id),
      source_id: Map.get(payload, :source_id) || Map.get(payload, :customer_id),
      source_system: payload.source_system || "api",
      connection_id: Map.get(payload, :connection_id),
      name: payload.name,
      company_name: Map.get(payload, :company_name),
      email: payload.email,
      phone: payload.phone,
      currency: payload.currency,
      entity_type: Map.get(payload, :entity_type),
      description: Map.get(payload, :description),
      credit_limit: Map.get(payload, :credit_limit),
      sales_rep_id: Map.get(payload, :sales_rep_id),
      price_level_id: Map.get(payload, :price_level_id),
      category_ids: Map.get(payload, :category_ids, []) || [],
      parent_id: Map.get(payload, :parent_id),
      subsidiary_of_id: Map.get(payload, :subsidiary_of_id),
      payment_terms: Map.get(payload, :payment_terms),
      billing_address: Entity.normalize_address(Map.get(payload, :billing_address)),
      shipping_address: Entity.normalize_address(Map.get(payload, :shipping_address)),
      contacts: Entity.normalize_contacts(Map.get(payload, :contacts)),
      tax_ids: Entity.normalize_tax_ids(Map.get(payload, :tax_ids)),
      tax_exempt: Map.get(payload, :tax_exempt, false),
      tax_exempt_status: Map.get(payload, :tax_exempt_status),
      tax_exempt_reason: Map.get(payload, :tax_exempt_reason),
      tax_exemption_certificate: Map.get(payload, :tax_exemption_certificate),
      dimensions: Map.get(payload, :dimensions, %{}) || %{},
      metadata: payload.metadata || %{}
    }
  end

  @doc """
  Converts the canonical struct into a deeply string-keyed, serialization friendly map.
  """
  def to_map(%__MODULE__{} = canonical) do
    CanonicalDoc.to_serializable_map(canonical)
  end
end
