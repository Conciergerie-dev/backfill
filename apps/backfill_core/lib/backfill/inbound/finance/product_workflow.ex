# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.ProductWorkflow do
  @moduledoc """
  Canonical product ingestion workflow.
  """
  alias Backfill.Inbound.Finance.{ProductReactor, ReactorHelpers}

  def process(tenant, params, opts \\ []) do
    ReactorHelpers.process_with_reactor(ProductReactor, tenant, params, "inbound.product", opts)
  end
end
