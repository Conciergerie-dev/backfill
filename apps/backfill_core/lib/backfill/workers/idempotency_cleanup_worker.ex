# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.IdempotencyCleanupWorker do
  @moduledoc """
  Deletes expired API idempotency records for all tenants.
  """

  use Oban.Worker, queue: :scheduler, max_attempts: 1, tags: ["maintenance", "idempotency"]

  require Logger

  alias Backfill.ApiClients
  alias Backfill.Tenants

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    now = DateTime.utc_now()

    Tenants.list_tenants()
    |> Enum.each(fn tenant ->
      deleted_count = ApiClients.delete_expired_idempotency_records(tenant.id, now)

      if deleted_count > 0 do
        Logger.info("API idempotency cleanup removed #{deleted_count} record(s)",
          tenant_id: tenant.id,
          count: deleted_count
        )
      end
    end)

    :ok
  end
end
