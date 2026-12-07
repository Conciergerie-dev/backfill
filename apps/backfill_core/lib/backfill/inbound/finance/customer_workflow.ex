# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.CustomerWorkflow do
  @moduledoc """
  Canonical customer ingestion workflow.
  """
  alias Backfill.Inbound.Finance.{CustomerReactor, ReactorHelpers}

  def process(tenant, params, opts \\ []) do
    ReactorHelpers.process_with_reactor(CustomerReactor, tenant, params, "inbound.customer", opts)
  end
end
