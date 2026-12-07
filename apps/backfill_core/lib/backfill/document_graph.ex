# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.DocumentGraph do
  @moduledoc """
  Context module for managing document relationships (edges) in the document graph.

  Provides a high-level API for creating, querying, and managing relationships
  between canonical documents (invoices, payments, refunds, etc.).

  ## Edge Types

  - `:settles` - Payment settles an Invoice (e.g., Stripe payment_intent.invoice)
  - `:causes` - Invoice causes a Payment to be created
  - `:fulfills` - Order fulfills a Quote/Subscription
  - `:refunds` - Refund/Credit Note refunds an Invoice or Payment
  - `:relates_to` - Generic relationship (manual linkage)

  ## Usage

      # Create an edge between payment and invoice
      {:ok, edge} = DocumentGraph.create_edge(
        tenant_id,
        {payment_id, "payment"},
        {invoice_id, "invoice"},
        :settles,
        source_system: "stripe",
        source_ref: "pi_123"
      )

      # Get all edges for a document
      edges = DocumentGraph.get_edges(document_id, tenant_id)

      # Get related documents of a specific type
      payments = DocumentGraph.get_related(invoice_id, :settles, tenant_id, direction: :incoming)

      # Get the settlement chain for an invoice (all payments that settle it)
      payments = DocumentGraph.get_settlement_chain(invoice_id, tenant_id)

      # Clean up edges when a document is tombstoned
      :ok = DocumentGraph.delete_edges_for_document(document_id, tenant_id)
  """

  alias Backfill.Domains.Document
  alias Backfill.Resources.DocumentEdge

  require Logger

  @type document_ref :: {String.t(), String.t()}
  @type edge_type :: :settles | :causes | :fulfills | :refunds | :relates_to

  @doc """
  Creates an edge between two documents.

  ## Parameters

  - `tenant_id` - The tenant ID
  - `source` - Tuple of `{document_id, document_type}` for the source document
  - `target` - Tuple of `{document_id, document_type}` for the target document
  - `edge_type` - The type of relationship (`:settles`, `:causes`, `:fulfills`, `:refunds`, `:relates_to`)
  - `opts` - Optional metadata:
    - `:source_system` - Which connector created the edge (e.g., "stripe")
    - `:source_ref` - Reference in the source system
    - `:metadata` - Additional context map

  ## Examples

      {:ok, edge} = DocumentGraph.create_edge(
        tenant_id,
        {payment_id, "payment"},
        {invoice_id, "invoice"},
        :settles,
        source_system: "stripe",
        source_ref: "pi_abc123"
      )
  """
  @spec create_edge(String.t(), document_ref(), document_ref(), edge_type(), keyword()) ::
          {:ok, DocumentEdge.t()} | {:error, term()}
  def create_edge(
        tenant_id,
        {source_id, source_type},
        {target_id, target_type},
        edge_type,
        opts \\ []
      ) do
    attrs = %{
      tenant_id: tenant_id,
      source_document_id: source_id,
      source_document_type: source_type,
      target_document_id: target_id,
      target_document_type: target_type,
      edge_type: edge_type,
      source_system: Keyword.get(opts, :source_system),
      source_ref: Keyword.get(opts, :source_ref),
      metadata: Keyword.get(opts, :metadata, %{})
    }

    create_opts =
      [tenant: tenant_id]
      |> maybe_put(:actor, Keyword.get(opts, :actor))

    case Document.create_document_edge(attrs, create_opts) do
      {:ok, edge} ->
        Logger.debug(
          "[DocumentGraph] Created #{edge_type} edge: #{source_type}/#{source_id} -> #{target_type}/#{target_id}"
        )

        {:ok, edge}

      {:error, error} ->
        Logger.warning("[DocumentGraph] Failed to create edge: #{inspect(error)}")
        {:error, error}
    end
  end

  defp maybe_put(opts, _key, nil), do: opts
  defp maybe_put(opts, key, value), do: Keyword.put(opts, key, value)

  @doc """
  Gets all edges for a document (where it's either source or target).

  ## Examples

      edges = DocumentGraph.get_edges(document_id, tenant_id)
  """
  @spec get_edges(String.t(), String.t()) :: [DocumentEdge.t()]
  def get_edges(document_id, tenant_id) do
    Document.get_edges_for_document!(document_id, tenant: tenant_id)
  end

  @doc """
  Gets related document IDs by edge type and direction.

  ## Parameters

  - `document_id` - The document to find relations for
  - `edge_type` - The type of relationship to filter by
  - `tenant_id` - The tenant ID
  - `opts` - Options:
    - `:direction` - `:incoming` (edges pointing TO this doc), `:outgoing` (edges FROM this doc), or `:both` (default)
    - `:include_withdrawn` - include soft-withdrawn settlement edges (default: `false`)

  ## Returns

  List of maps with `%{document_id: id, document_type: type, edge: edge}` for related documents.

  ## Examples

      # Get all payments that settle this invoice (incoming settles edges)
      payments = DocumentGraph.get_related(invoice_id, :settles, tenant_id, direction: :incoming)
      # => [%{document_id: "pay_123", document_type: "payment", edge: %DocumentEdge{}}]

      # Get all invoices this payment settles (outgoing settles edges)
      invoices = DocumentGraph.get_related(payment_id, :settles, tenant_id, direction: :outgoing)
  """
  @spec get_related(String.t(), edge_type(), String.t(), keyword()) :: [map()]
  def get_related(document_id, edge_type, tenant_id, opts \\ []) do
    direction = Keyword.get(opts, :direction, :both)
    include_withdrawn? = Keyword.get(opts, :include_withdrawn, false)

    case direction do
      :incoming ->
        # Edges where this document is the TARGET
        Document.get_edges_to_document!(document_id, tenant: tenant_id)
        |> Enum.filter(&related_edge?(&1, edge_type, include_withdrawn?))
        |> Enum.map(fn edge ->
          %{
            document_id: edge.source_document_id,
            document_type: edge.source_document_type,
            edge: edge
          }
        end)

      :outgoing ->
        # Edges where this document is the SOURCE
        Document.get_edges_from_document!(document_id, tenant: tenant_id)
        |> Enum.filter(&related_edge?(&1, edge_type, include_withdrawn?))
        |> Enum.map(fn edge ->
          %{
            document_id: edge.target_document_id,
            document_type: edge.target_document_type,
            edge: edge
          }
        end)

      :both ->
        incoming =
          get_related(document_id, edge_type, tenant_id,
            direction: :incoming,
            include_withdrawn: include_withdrawn?
          )

        outgoing =
          get_related(document_id, edge_type, tenant_id,
            direction: :outgoing,
            include_withdrawn: include_withdrawn?
          )

        incoming ++ outgoing
    end
  end

  defp related_edge?(edge, edge_type, include_withdrawn?) do
    edge.edge_type == edge_type and
      (include_withdrawn? or edge_type != :settles or
         get_in(edge.metadata || %{}, ["application_status"]) != "withdrawn")
  end

  @doc """
  Gets the settlement chain for an invoice - all payments that settle it.

  This is a convenience function that returns the source documents
  of all `:settles` edges pointing to the given invoice.

  ## Examples

      payments = DocumentGraph.get_settlement_chain(invoice_id, tenant_id)
      # => [%{document_id: "pay_123", document_type: "payment", edge: %DocumentEdge{}}]
  """
  @spec get_settlement_chain(String.t(), String.t()) :: [map()]
  def get_settlement_chain(invoice_id, tenant_id) do
    get_related(invoice_id, :settles, tenant_id, direction: :incoming)
  end

  @doc """
  Gets all documents that a payment settles.

  Inverse of `get_settlement_chain/2` - returns invoices settled by this payment.

  ## Examples

      invoices = DocumentGraph.get_settled_documents(payment_id, tenant_id)
  """
  @spec get_settled_documents(String.t(), String.t()) :: [map()]
  def get_settled_documents(payment_id, tenant_id) do
    get_related(payment_id, :settles, tenant_id, direction: :outgoing)
  end

  @doc """
  Deletes all edges for a document (both incoming and outgoing).

  Use this when a document is tombstoned to clean up the graph.

  ## Examples

      :ok = DocumentGraph.delete_edges_for_document(document_id, tenant_id)
  """
  @spec delete_edges_for_document(String.t(), String.t()) :: :ok | {:error, term()}
  def delete_edges_for_document(document_id, tenant_id) do
    edges = get_edges(document_id, tenant_id)

    results =
      Enum.map(edges, fn edge ->
        Document.destroy_document_edge(edge, tenant: tenant_id)
      end)

    errors = Enum.filter(results, &match?({:error, _}, &1))

    if Enum.empty?(errors) do
      Logger.debug("[DocumentGraph] Deleted #{length(edges)} edges for document #{document_id}")
      :ok
    else
      Logger.warning("[DocumentGraph] Failed to delete some edges: #{inspect(errors)}")
      {:error, {:partial_delete, errors}}
    end
  end

  @doc """
  Deletes a specific edge between two documents.

  ## Examples

      :ok = DocumentGraph.delete_edge(source_id, target_id, :settles, tenant_id)
  """
  @spec delete_edge(String.t(), String.t(), edge_type(), String.t()) :: :ok | {:error, term()}
  def delete_edge(source_id, target_id, edge_type, tenant_id) do
    # Find the specific edge
    edges =
      Document.get_edges_from_document!(source_id, tenant: tenant_id)
      |> Enum.filter(fn edge ->
        edge.target_document_id == target_id && edge.edge_type == edge_type
      end)

    case edges do
      [] ->
        {:error, :not_found}

      [edge] ->
        Document.destroy_document_edge(edge, tenant: tenant_id)

      _multiple ->
        # This shouldn't happen due to unique constraint, but handle it
        {:error, :multiple_edges_found}
    end
  end

  @doc """
  Returns all valid edge types.
  """
  @spec edge_types() :: [edge_type()]
  def edge_types, do: DocumentEdge.edge_types()
end
