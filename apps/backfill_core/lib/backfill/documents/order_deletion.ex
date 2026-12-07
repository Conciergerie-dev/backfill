# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.OrderDeletion do
  @moduledoc "Removes a quote or purchase order together with its document links."
  alias Backfill.Domains.Document
  alias Backfill.Repo
  alias Backfill.Resources.Finance.{PurchaseOrder, Quote}

  def delete(%resource{} = order, opts) when resource in [PurchaseOrder, Quote] do
    Repo.with_tenant(Keyword.fetch!(opts, :tenant), fn ->
      Repo.transact(fn -> delete_with_edges(order, opts) end)
    end)
    |> case do
      {:ok, :deleted} -> :ok
      error -> error
    end
  end

  defp delete_with_edges(order, opts) do
    with {:ok, edges} <- Document.get_edges_for_document(order.id, opts),
         :ok <- unlink(edges, opts),
         :ok <- Ash.destroy(order, opts) do
      {:ok, :deleted}
    end
  end

  defp unlink([], _opts), do: :ok

  defp unlink([edge | edges], opts) do
    with :ok <- Ash.destroy(edge, opts), do: unlink(edges, opts)
  end
end
