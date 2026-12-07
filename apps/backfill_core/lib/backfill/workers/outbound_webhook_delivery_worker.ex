# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.OutboundWebhookDeliveryWorker do
  @moduledoc """
  Delivers outbound webhook events to registered API endpoints.
  """
  use Oban.Worker, queue: :webhooks, max_attempts: 8, tags: ["webhooks"]

  alias Backfill.Webhooks

  require Logger

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{"tenant_id" => tenant_id, "delivery_id" => delivery_id},
        attempt: attempt
      }) do
    Backfill.TenantContext.with(tenant_id, fn ->
      case Webhooks.get_delivery_with_endpoint(tenant_id, delivery_id) do
        nil ->
          Logger.warning(
            "[OutboundWebhookDeliveryWorker] Delivery not found: tenant_id=#{tenant_id}, delivery_id=#{delivery_id}"
          )

          :ok

        delivery ->
          Webhooks.deliver(delivery, attempt)
      end
    end)
  end
end
