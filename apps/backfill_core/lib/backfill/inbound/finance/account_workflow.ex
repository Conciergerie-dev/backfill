# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.AccountWorkflow do
  @moduledoc """
  Canonical account (chart of accounts) ingestion workflow.

  Wraps `AccountReactor` in the shared `ReactorHelpers` boundary so connector
  `ingest.canonical("account", ...)` gets the same quarantine, telemetry, and
  workflow tracking as every other canonical type. Account persistence is an
  idempotent upsert on `:source_identity`
  (`tenant_id`/`connection_id`/`source_system`/`source_id`), so replaying a
  migration backfill page converges on one canonical account per source id.
  """
  alias Backfill.Inbound.Finance.{AccountReactor, ReactorHelpers}

  def process(tenant, params, opts \\ []) do
    ReactorHelpers.process_with_reactor(AccountReactor, tenant, params, "inbound.account", opts)
  end
end
