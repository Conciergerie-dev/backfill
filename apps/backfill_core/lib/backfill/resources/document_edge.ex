# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.DocumentEdge do
  @moduledoc """
  Ash resource for document edges - relationships between canonical documents.

  Document edges represent semantic relationships like:
  - `settles` - Payment settles an Invoice (e.g., Stripe payment_intent.invoice)
  - `causes` - Invoice causes a Payment to be created
  - `fulfills` - Order fulfills a Quote/Subscription
  - `refunds` - Refund/Credit Note refunds an Invoice or Payment
  - `relates_to` - Generic relationship (manual linkage)
  - `matches` - Bank transaction matches an Invoice/Bill (reconciliation)
  - `transfers_to` - Bank transaction transfers to another bank transaction

  Uses polymorphic references since documents live in different tables.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Document,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  @edge_types [
    :settles,
    :causes,
    :fulfills,
    :refunds,
    :relates_to,
    :matches,
    :transfers_to,
    :disputes
  ]

  postgres do
    table("document_edges")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id, writable?: true)
    attribute(:tenant_id, :uuid, allow_nil?: false)

    # Source document (polymorphic)
    attribute :source_document_type, :string do
      allow_nil?(false)
      description("Type of the source document (e.g., 'payment', 'invoice')")
    end

    attribute :source_document_id, :uuid do
      allow_nil?(false)
      description("UUID of the source document")
    end

    # Target document (polymorphic)
    attribute :target_document_type, :string do
      allow_nil?(false)
      description("Type of the target document (e.g., 'invoice', 'payment')")
    end

    attribute :target_document_id, :uuid do
      allow_nil?(false)
      description("UUID of the target document")
    end

    # Edge type
    attribute :edge_type, :atom do
      constraints(one_of: @edge_types)
      allow_nil?(false)
      description("Semantic relationship type between documents")
    end

    # Optional metadata
    attribute :metadata, :map do
      default(%{})
      allow_nil?(false)
      description("Additional context about the relationship")
    end

    # Source system tracking
    attribute :source_system, :string do
      description("Which connector created this edge (e.g., 'stripe')")
    end

    attribute :source_ref, :string do
      description("Reference in source system (e.g., Stripe charge ID)")
    end

    timestamps(type: :utc_datetime_usec)
  end

  identities do
    identity(:unique_edge, [:tenant_id, :source_document_id, :target_document_id, :edge_type])
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )
  end

  actions do
    defaults([:read, :destroy])

    create :create do
      primary?(true)

      accept([
        :tenant_id,
        :source_document_type,
        :source_document_id,
        :target_document_type,
        :target_document_id,
        :edge_type,
        :metadata,
        :source_system,
        :source_ref
      ])

      # Upsert on the unique edge identity - if edge exists, update metadata
      upsert?(true)
      upsert_identity(:unique_edge)
      upsert_fields([:metadata, :source_system, :source_ref, :updated_at])
    end

    read :for_document do
      description("Get all edges where document is source or target")

      argument(:document_id, :uuid, allow_nil?: false)

      filter(
        expr(source_document_id == ^arg(:document_id) or target_document_id == ^arg(:document_id))
      )
    end

    read :from_document do
      description("Get all edges where document is the source")

      argument(:document_id, :uuid, allow_nil?: false)
      argument(:edge_type, :atom, constraints: [one_of: @edge_types])

      filter(expr(source_document_id == ^arg(:document_id)))

      prepare(fn query, _context ->
        case Ash.Query.get_argument(query, :edge_type) do
          nil -> query
          type -> Ash.Query.do_filter(query, edge_type: type)
        end
      end)
    end

    read :to_document do
      description("Get all edges where document is the target")

      argument(:document_id, :uuid, allow_nil?: false)
      argument(:edge_type, :atom, constraints: [one_of: @edge_types])

      filter(expr(target_document_id == ^arg(:document_id)))

      prepare(fn query, _context ->
        case Ash.Query.get_argument(query, :edge_type) do
          nil -> query
          type -> Ash.Query.do_filter(query, edge_type: type)
        end
      end)
    end

    read :by_type do
      description("Get all edges of a specific type")

      argument(:edge_type, :atom, allow_nil?: false, constraints: [one_of: @edge_types])

      filter(expr(edge_type == ^arg(:edge_type)))
    end

    read :bank_mutation_links do
      description("Load exact bank mutation projection edges for a bounded transaction set")

      argument(:document_ids, {:array, :uuid}, allow_nil?: false)

      filter(
        expr(
          source_document_type == "bank_transaction" and
            source_document_id in ^arg(:document_ids) and edge_type in [:causes, :matches]
        )
      )
    end

    update :update_metadata do
      description("Update edge metadata")

      accept([:metadata])
    end
  end

  @doc """
  Returns the list of valid edge types.
  """
  def edge_types, do: @edge_types
end
