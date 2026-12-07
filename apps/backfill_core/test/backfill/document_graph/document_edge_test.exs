# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.DocumentGraph.DocumentEdgeTest do
  @moduledoc """
  Tests for the DocumentEdge resource - document relationship tracking.
  """
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Document
  alias Backfill.Domains.Platform
  alias Backfill.Repo
  alias Backfill.Resources.DocumentEdge

  setup do
    tenant_id = Ecto.UUID.generate()
    Repo.put_tenant(tenant_id)

    tenant = Platform.create_tenant!(%{id: tenant_id, name: "Test Corp", slug: "test"})

    # Create some test document IDs (we don't need actual documents for edge tests)
    invoice_id = Ecto.UUID.generate()
    payment_id = Ecto.UUID.generate()
    refund_id = Ecto.UUID.generate()

    on_exit(fn -> Repo.clear_tenant() end)

    {:ok, tenant: tenant, invoice_id: invoice_id, payment_id: payment_id, refund_id: refund_id}
  end

  describe "create edge" do
    test "creates a settles edge between payment and invoice", %{
      tenant: tenant,
      invoice_id: invoice_id,
      payment_id: payment_id
    } do
      edge =
        Document.create_document_edge!(
          %{
            tenant_id: tenant.id,
            source_document_type: "payment",
            source_document_id: payment_id,
            target_document_type: "invoice",
            target_document_id: invoice_id,
            edge_type: :settles,
            source_system: "stripe",
            source_ref: "pi_123"
          },
          tenant: tenant.id
        )

      assert edge.source_document_type == "payment"
      assert edge.source_document_id == payment_id
      assert edge.target_document_type == "invoice"
      assert edge.target_document_id == invoice_id
      assert edge.edge_type == :settles
      assert edge.source_system == "stripe"
      assert edge.source_ref == "pi_123"
      assert edge.metadata == %{}
    end

    test "creates edge with metadata", %{
      tenant: tenant,
      invoice_id: invoice_id,
      payment_id: payment_id
    } do
      edge =
        Document.create_document_edge!(
          %{
            tenant_id: tenant.id,
            source_document_type: "payment",
            source_document_id: payment_id,
            target_document_type: "invoice",
            target_document_id: invoice_id,
            edge_type: :settles,
            metadata: %{"amount_applied" => "100.00", "partial" => false}
          },
          tenant: tenant.id
        )

      assert edge.metadata == %{"amount_applied" => "100.00", "partial" => false}
    end

    test "upserts on duplicate edge (updates metadata)", %{
      tenant: tenant,
      invoice_id: invoice_id,
      payment_id: payment_id
    } do
      # Create initial edge
      edge1 =
        Document.create_document_edge!(
          %{
            tenant_id: tenant.id,
            source_document_type: "payment",
            source_document_id: payment_id,
            target_document_type: "invoice",
            target_document_id: invoice_id,
            edge_type: :settles,
            metadata: %{"version" => 1}
          },
          tenant: tenant.id
        )

      # Create same edge again - should upsert
      edge2 =
        Document.create_document_edge!(
          %{
            tenant_id: tenant.id,
            source_document_type: "payment",
            source_document_id: payment_id,
            target_document_type: "invoice",
            target_document_id: invoice_id,
            edge_type: :settles,
            metadata: %{"version" => 2}
          },
          tenant: tenant.id
        )

      # Same ID (upserted, not new)
      assert edge1.id == edge2.id
      # Metadata updated
      assert edge2.metadata == %{"version" => 2}
    end

    test "allows different edge types between same documents", %{
      tenant: tenant,
      invoice_id: invoice_id,
      payment_id: payment_id
    } do
      # Create settles edge
      edge1 =
        Document.create_document_edge!(
          %{
            tenant_id: tenant.id,
            source_document_type: "payment",
            source_document_id: payment_id,
            target_document_type: "invoice",
            target_document_id: invoice_id,
            edge_type: :settles
          },
          tenant: tenant.id
        )

      # Create relates_to edge between same documents
      edge2 =
        Document.create_document_edge!(
          %{
            tenant_id: tenant.id,
            source_document_type: "payment",
            source_document_id: payment_id,
            target_document_type: "invoice",
            target_document_id: invoice_id,
            edge_type: :relates_to
          },
          tenant: tenant.id
        )

      # Different edges
      assert edge1.id != edge2.id
      assert edge1.edge_type == :settles
      assert edge2.edge_type == :relates_to
    end

    test "supports all edge types", %{tenant: tenant} do
      edge_types = [:settles, :causes, :fulfills, :refunds, :relates_to]

      for edge_type <- edge_types do
        edge =
          Document.create_document_edge!(
            %{
              tenant_id: tenant.id,
              source_document_type: "document",
              source_document_id: Ecto.UUID.generate(),
              target_document_type: "document",
              target_document_id: Ecto.UUID.generate(),
              edge_type: edge_type
            },
            tenant: tenant.id
          )

        assert edge.edge_type == edge_type
      end
    end
  end

  describe "query edges" do
    setup %{
      tenant: tenant,
      invoice_id: invoice_id,
      payment_id: payment_id,
      refund_id: refund_id
    } do
      # Create test edges:
      # payment --settles--> invoice
      # refund --refunds--> payment
      # refund --relates_to--> invoice

      edge_settles =
        Document.create_document_edge!(
          %{
            tenant_id: tenant.id,
            source_document_type: "payment",
            source_document_id: payment_id,
            target_document_type: "invoice",
            target_document_id: invoice_id,
            edge_type: :settles
          },
          tenant: tenant.id
        )

      edge_refunds =
        Document.create_document_edge!(
          %{
            tenant_id: tenant.id,
            source_document_type: "refund",
            source_document_id: refund_id,
            target_document_type: "payment",
            target_document_id: payment_id,
            edge_type: :refunds
          },
          tenant: tenant.id
        )

      edge_relates =
        Document.create_document_edge!(
          %{
            tenant_id: tenant.id,
            source_document_type: "refund",
            source_document_id: refund_id,
            target_document_type: "invoice",
            target_document_id: invoice_id,
            edge_type: :relates_to
          },
          tenant: tenant.id
        )

      {:ok, edge_settles: edge_settles, edge_refunds: edge_refunds, edge_relates: edge_relates}
    end

    test "get_edges_for_document returns all edges (source or target)", %{
      tenant: tenant,
      payment_id: payment_id,
      edge_settles: edge_settles,
      edge_refunds: edge_refunds
    } do
      edges = Document.get_edges_for_document!(payment_id, tenant: tenant.id)

      edge_ids = Enum.map(edges, & &1.id) |> MapSet.new()

      # Payment is source in settles, target in refunds
      assert edge_settles.id in edge_ids
      assert edge_refunds.id in edge_ids
      assert length(edges) == 2
    end

    test "get_edges_from_document returns outgoing edges", %{
      tenant: tenant,
      refund_id: refund_id,
      edge_refunds: edge_refunds,
      edge_relates: edge_relates
    } do
      edges = Document.get_edges_from_document!(refund_id, tenant: tenant.id)

      edge_ids = Enum.map(edges, & &1.id) |> MapSet.new()

      # Refund is source in both refunds and relates_to
      assert edge_refunds.id in edge_ids
      assert edge_relates.id in edge_ids
      assert length(edges) == 2
    end

    test "get_edges_from_document with edge_type filter", %{
      tenant: tenant,
      refund_id: refund_id,
      edge_refunds: edge_refunds
    } do
      edges =
        DocumentEdge
        |> Ash.Query.for_read(:from_document, %{document_id: refund_id, edge_type: :refunds})
        |> Ash.read!(tenant: tenant.id)

      assert length(edges) == 1
      assert hd(edges).id == edge_refunds.id
    end

    test "get_edges_to_document returns incoming edges", %{
      tenant: tenant,
      invoice_id: invoice_id,
      edge_settles: edge_settles,
      edge_relates: edge_relates
    } do
      edges = Document.get_edges_to_document!(invoice_id, tenant: tenant.id)

      edge_ids = Enum.map(edges, & &1.id) |> MapSet.new()

      # Invoice is target in settles and relates_to
      assert edge_settles.id in edge_ids
      assert edge_relates.id in edge_ids
      assert length(edges) == 2
    end

    test "get_edges_by_type returns edges of specific type", %{
      tenant: tenant,
      edge_settles: edge_settles
    } do
      edges = Document.get_edges_by_type!(:settles, tenant: tenant.id)

      assert length(edges) == 1
      assert hd(edges).id == edge_settles.id
    end
  end

  describe "delete edge" do
    test "destroys edge", %{tenant: tenant, invoice_id: invoice_id, payment_id: payment_id} do
      edge =
        Document.create_document_edge!(
          %{
            tenant_id: tenant.id,
            source_document_type: "payment",
            source_document_id: payment_id,
            target_document_type: "invoice",
            target_document_id: invoice_id,
            edge_type: :settles
          },
          tenant: tenant.id
        )

      assert :ok = Document.destroy_document_edge!(edge, tenant: tenant.id)

      # Should be gone
      edges = Document.get_edges_for_document!(payment_id, tenant: tenant.id)
      assert edges == []
    end
  end

  describe "tenant isolation" do
    test "edges are isolated by tenant", %{
      tenant: tenant,
      invoice_id: invoice_id,
      payment_id: payment_id
    } do
      # Create edge in tenant A
      Document.create_document_edge!(
        %{
          tenant_id: tenant.id,
          source_document_type: "payment",
          source_document_id: payment_id,
          target_document_type: "invoice",
          target_document_id: invoice_id,
          edge_type: :settles
        },
        tenant: tenant.id
      )

      # Create tenant B
      tenant_b_id = Ecto.UUID.generate()
      Repo.put_tenant(tenant_b_id)
      _tenant_b = Platform.create_tenant!(%{id: tenant_b_id, name: "Other Corp", slug: "other"})

      # Query from tenant B - should not see tenant A's edges
      edges_b = Document.get_edges_for_document!(payment_id, tenant: tenant_b_id)
      assert edges_b == []

      # Query from tenant A - should see the edge
      Repo.put_tenant(tenant.id)
      edges_a = Document.get_edges_for_document!(payment_id, tenant: tenant.id)
      assert length(edges_a) == 1
    end
  end

  describe "edge_types/0" do
    test "returns all valid edge types" do
      types = DocumentEdge.edge_types()

      assert :settles in types
      assert :causes in types
      assert :fulfills in types
      assert :refunds in types
      assert :relates_to in types
      assert :matches in types
      assert :transfers_to in types
      assert :disputes in types
      assert length(types) == 8
    end
  end
end
