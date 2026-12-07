# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.VersionedLineItems do
  @moduledoc """
  Writes canonical versions and their normalized document lines.
  Quote and purchase order edits update the resource in the same transaction.
  """

  alias Backfill.Canonical
  alias Backfill.Documents.LinesPersistence
  alias Backfill.Documents.Versioning
  alias Backfill.Domains.Document
  alias Backfill.Platform.EntitySerializer
  alias Backfill.Repo
  alias Backfill.Resources.Finance.{PurchaseOrder, Quote, SalesOrder}

  @doc "Save an edited quote or purchase order together with its version, policy job and lines."
  def update_with_lines(%resource{} = record, attrs, tenant_id, actor, build_canonical)
      when resource in [Quote, PurchaseOrder] do
    operation = fn ->
      changeset =
        Ash.Changeset.for_update(record, :update, attrs, tenant: tenant_id, actor: actor)

      with {:ok, updated} <- Ash.update(changeset),
           {:ok, parent} <-
             Document.get_latest_document_version(record.id,
               tenant: tenant_id,
               actor: actor,
               not_found_error?: false
             ),
           {:ok, _version} <-
             persist_canonical(updated, tenant_id, build_canonical.(updated),
               parent_version_id: parent && parent.id,
               actor: actor
             ) do
        {:ok, updated}
      end
    end

    Repo.transact(fn -> Repo.with_tenant(tenant_id, operation) end)
  end

  def persist_canonical(%{tenant_id: tenant_id} = record, tenant_id, %module{} = canonical, opts) do
    type = document_type(record, canonical)
    actor = Keyword.fetch!(opts, :actor)
    lines = Enum.map(canonical.line_items || [], &EntitySerializer.to_map/1)

    with {:ok, version} <-
           Versioning.create_version_and_enqueue(record, type, tenant_id,
             payload_map: module.to_map(canonical),
             parent_version_id: opts[:parent_version_id],
             actor: actor
           ),
         {:ok, _} <-
           LinesPersistence.persist_lines(tenant_id, record.id, version.id, lines, actor: actor) do
      {:ok, version}
    end
  end

  defp document_type(%Quote{}, %Canonical.Quote{}), do: "finance.quote"
  defp document_type(%PurchaseOrder{}, %Canonical.PurchaseOrder{}), do: "finance.purchase_order"
  defp document_type(%SalesOrder{}, %Canonical.SalesOrder{}), do: "finance.sales_order"
end
