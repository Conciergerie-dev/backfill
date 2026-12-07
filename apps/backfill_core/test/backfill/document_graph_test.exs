# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.DocumentGraphTest do
  @moduledoc """
  Tests for the DocumentGraph context module - high-level API for document relationships.
  """
  use Backfill.DataCase, async: false

  alias Backfill.DocumentGraph
  alias Backfill.Domains.Platform
  alias Backfill.Repo

  setup do
    tenant_id = Ecto.UUID.generate()
    Repo.put_tenant(tenant_id)

    tenant = Platform.create_tenant!(%{id: tenant_id, name: "Test Corp", slug: "test"})

    # Create test document IDs
    invoice_id = Ecto.UUID.generate()
    payment_id = Ecto.UUID.generate()
    payment2_id = Ecto.UUID.generate()
    refund_id = Ecto.UUID.generate()

    on_exit(fn -> Repo.clear_tenant() end)

    {:ok,
     tenant: tenant,
     invoice_id: invoice_id,
     payment_id: payment_id,
     payment2_id: payment2_id,
     refund_id: refund_id}
  end

  describe "create_edge/5" do
    test "creates edge between documents", %{
      tenant: tenant,
      invoice_id: invoice_id,
      payment_id: payment_id
    } do
      {:ok, edge} =
        DocumentGraph.create_edge(
          tenant.id,
          {payment_id, "payment"},
          {invoice_id, "invoice"},
          :settles,
          source_system: "stripe",
          source_ref: "pi_123"
        )

      assert edge.source_document_id == payment_id
      assert edge.source_document_type == "payment"
      assert edge.target_document_id == invoice_id
      assert edge.target_document_type == "invoice"
      assert edge.edge_type == :settles
      assert edge.source_system == "stripe"
      assert edge.source_ref == "pi_123"
    end

    test "creates edge with metadata", %{
      tenant: tenant,
      invoice_id: invoice_id,
      payment_id: payment_id
    } do
      {:ok, edge} =
        DocumentGraph.create_edge(
          tenant.id,
          {payment_id, "payment"},
          {invoice_id, "invoice"},
          :settles,
          metadata: %{"amount_applied" => "100.00"}
        )

      assert edge.metadata == %{"amount_applied" => "100.00"}
    end

    test "upserts on duplicate edge", %{
      tenant: tenant,
      invoice_id: invoice_id,
      payment_id: payment_id
    } do
      {:ok, edge1} =
        DocumentGraph.create_edge(
          tenant.id,
          {payment_id, "payment"},
          {invoice_id, "invoice"},
          :settles,
          metadata: %{"version" => 1}
        )

      {:ok, edge2} =
        DocumentGraph.create_edge(
          tenant.id,
          {payment_id, "payment"},
          {invoice_id, "invoice"},
          :settles,
          metadata: %{"version" => 2}
        )

      # Same edge ID - upserted
      assert edge1.id == edge2.id
      # Updated metadata
      assert edge2.metadata == %{"version" => 2}
    end
  end

  describe "get_edges/2" do
    test "returns all edges for a document", %{
      tenant: tenant,
      invoice_id: invoice_id,
      payment_id: payment_id,
      refund_id: refund_id
    } do
      # payment --settles--> invoice
      {:ok, _} =
        DocumentGraph.create_edge(
          tenant.id,
          {payment_id, "payment"},
          {invoice_id, "invoice"},
          :settles
        )

      # refund --refunds--> payment
      {:ok, _} =
        DocumentGraph.create_edge(
          tenant.id,
          {refund_id, "refund"},
          {payment_id, "payment"},
          :refunds
        )

      # Payment should have 2 edges (outgoing settles, incoming refunds)
      edges = DocumentGraph.get_edges(payment_id, tenant.id)
      assert length(edges) == 2
    end
  end

  describe "get_related/4" do
    setup %{
      tenant: tenant,
      invoice_id: invoice_id,
      payment_id: payment_id,
      payment2_id: payment2_id
    } do
      # Create multiple payments settling one invoice
      {:ok, _} =
        DocumentGraph.create_edge(
          tenant.id,
          {payment_id, "payment"},
          {invoice_id, "invoice"},
          :settles
        )

      {:ok, _} =
        DocumentGraph.create_edge(
          tenant.id,
          {payment2_id, "payment"},
          {invoice_id, "invoice"},
          :settles
        )

      :ok
    end

    test "gets incoming related documents", %{
      tenant: tenant,
      invoice_id: invoice_id,
      payment_id: payment_id,
      payment2_id: payment2_id
    } do
      # Get payments that settle this invoice
      related = DocumentGraph.get_related(invoice_id, :settles, tenant.id, direction: :incoming)

      assert length(related) == 2
      doc_ids = Enum.map(related, & &1.document_id) |> MapSet.new()
      assert payment_id in doc_ids
      assert payment2_id in doc_ids

      # All should be payments
      assert Enum.all?(related, &(&1.document_type == "payment"))
    end

    test "gets outgoing related documents", %{
      tenant: tenant,
      invoice_id: invoice_id,
      payment_id: payment_id
    } do
      # Get invoices this payment settles
      related = DocumentGraph.get_related(payment_id, :settles, tenant.id, direction: :outgoing)

      assert length(related) == 1
      assert hd(related).document_id == invoice_id
      assert hd(related).document_type == "invoice"
    end

    test "gets both directions by default", %{tenant: tenant, invoice_id: invoice_id} do
      # Invoice has 2 incoming settles edges
      related = DocumentGraph.get_related(invoice_id, :settles, tenant.id)
      assert length(related) == 2
    end
  end

  describe "get_settlement_chain/2" do
    test "returns payments that settle an invoice", %{
      tenant: tenant,
      invoice_id: invoice_id,
      payment_id: payment_id,
      payment2_id: payment2_id
    } do
      {:ok, _} =
        DocumentGraph.create_edge(
          tenant.id,
          {payment_id, "payment"},
          {invoice_id, "invoice"},
          :settles
        )

      {:ok, _} =
        DocumentGraph.create_edge(
          tenant.id,
          {payment2_id, "payment"},
          {invoice_id, "invoice"},
          :settles
        )

      chain = DocumentGraph.get_settlement_chain(invoice_id, tenant.id)

      assert length(chain) == 2
      payment_ids = Enum.map(chain, & &1.document_id) |> MapSet.new()
      assert payment_id in payment_ids
      assert payment2_id in payment_ids
    end

    test "returns empty list when no payments settle invoice", %{
      tenant: tenant,
      invoice_id: invoice_id
    } do
      chain = DocumentGraph.get_settlement_chain(invoice_id, tenant.id)
      assert chain == []
    end

    test "excludes withdrawn settlement edges unless explicitly requested", %{
      tenant: tenant,
      invoice_id: invoice_id,
      payment_id: payment_id
    } do
      assert {:ok, _edge} =
               DocumentGraph.create_edge(
                 tenant.id,
                 {payment_id, "payment"},
                 {invoice_id, "invoice"},
                 :settles,
                 metadata: %{"application_status" => "withdrawn", "amount" => "25"}
               )

      assert DocumentGraph.get_settlement_chain(invoice_id, tenant.id) == []
      assert DocumentGraph.get_settled_documents(payment_id, tenant.id) == []

      assert [%{document_id: ^payment_id}] =
               DocumentGraph.get_related(invoice_id, :settles, tenant.id,
                 direction: :incoming,
                 include_withdrawn: true
               )
    end
  end

  describe "get_settled_documents/2" do
    test "returns invoices settled by a payment", %{
      tenant: tenant,
      invoice_id: invoice_id,
      payment_id: payment_id
    } do
      {:ok, _} =
        DocumentGraph.create_edge(
          tenant.id,
          {payment_id, "payment"},
          {invoice_id, "invoice"},
          :settles
        )

      settled = DocumentGraph.get_settled_documents(payment_id, tenant.id)

      assert length(settled) == 1
      assert hd(settled).document_id == invoice_id
    end
  end

  describe "delete_edges_for_document/2" do
    test "deletes all edges for a document", %{
      tenant: tenant,
      invoice_id: invoice_id,
      payment_id: payment_id,
      refund_id: refund_id
    } do
      # Create edges
      {:ok, _} =
        DocumentGraph.create_edge(
          tenant.id,
          {payment_id, "payment"},
          {invoice_id, "invoice"},
          :settles
        )

      {:ok, _} =
        DocumentGraph.create_edge(
          tenant.id,
          {refund_id, "refund"},
          {payment_id, "payment"},
          :refunds
        )

      # Payment has 2 edges
      assert length(DocumentGraph.get_edges(payment_id, tenant.id)) == 2

      # Delete all edges for payment
      assert :ok = DocumentGraph.delete_edges_for_document(payment_id, tenant.id)

      # No more edges
      assert DocumentGraph.get_edges(payment_id, tenant.id) == []
    end

    test "returns :ok when document has no edges", %{tenant: tenant} do
      doc_id = Ecto.UUID.generate()
      assert :ok = DocumentGraph.delete_edges_for_document(doc_id, tenant.id)
    end
  end

  describe "delete_edge/4" do
    test "deletes a specific edge", %{
      tenant: tenant,
      invoice_id: invoice_id,
      payment_id: payment_id
    } do
      {:ok, _} =
        DocumentGraph.create_edge(
          tenant.id,
          {payment_id, "payment"},
          {invoice_id, "invoice"},
          :settles
        )

      assert :ok = DocumentGraph.delete_edge(payment_id, invoice_id, :settles, tenant.id)

      # Edge should be gone
      assert DocumentGraph.get_edges(payment_id, tenant.id) == []
    end

    test "returns error when edge not found", %{tenant: tenant} do
      source_id = Ecto.UUID.generate()
      target_id = Ecto.UUID.generate()

      assert {:error, :not_found} =
               DocumentGraph.delete_edge(source_id, target_id, :settles, tenant.id)
    end
  end

  describe "edge_types/0" do
    test "returns all valid edge types" do
      types = DocumentGraph.edge_types()

      assert :settles in types
      assert :causes in types
      assert :fulfills in types
      assert :refunds in types
      assert :relates_to in types
    end
  end
end
