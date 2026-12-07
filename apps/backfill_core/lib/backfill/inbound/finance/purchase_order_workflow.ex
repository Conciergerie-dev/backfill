# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.PurchaseOrderWorkflow do
  @moduledoc """
  Canonical purchase order ingestion workflow.
  """
  alias Backfill.Inbound.Finance.{PurchaseOrderReactor, ReactorHelpers}

  @document_type "finance.purchase_order"

  def process(tenant, params, opts \\ []) do
    ReactorHelpers.process_with_reactor(
      PurchaseOrderReactor,
      tenant,
      params,
      "inbound.purchase_order",
      opts
    )
  end

  def update(purchase_order, attrs, opts \\ []) do
    ReactorHelpers.update_document(purchase_order, attrs, @document_type, opts)
  end

  def delete(purchase_order, opts \\ []) do
    ReactorHelpers.delete_or_void_document(purchase_order, @document_type, opts)
  end
end
