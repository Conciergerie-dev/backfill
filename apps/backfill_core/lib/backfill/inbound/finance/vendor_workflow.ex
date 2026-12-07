# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.VendorWorkflow do
  @moduledoc """
  Canonical vendor ingestion workflow.

  Wraps `VendorReactor` in the shared `ReactorHelpers` boundary so connector
  `ingest.canonical("vendor", ...)` gets the same quarantine, telemetry, and
  workflow tracking as every other canonical type. Vendor persistence is an
  idempotent upsert on `:source_identity`
  (`tenant_id`/`connection_id`/`source_system`/`source_id`), so replaying a
  migration backfill page converges on one canonical vendor per source id.
  """
  alias Backfill.Inbound.Finance.{ReactorHelpers, VendorReactor}

  def process(tenant, params, opts \\ []) do
    ReactorHelpers.process_with_reactor(VendorReactor, tenant, params, "inbound.vendor", opts)
  end
end
