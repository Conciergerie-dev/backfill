# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.RecurringTemplateScheduler do
  @moduledoc """
  Enqueues due recurring template instantiation jobs.
  """
  use Oban.Worker,
    queue: :scheduler,
    max_attempts: 1,
    priority: 0,
    tags: ["scheduler", "recurring_templates"]

  require Logger

  alias Backfill.Domains.Finance
  alias Backfill.Provenance.{RecurringInvoiceOccurrence, RecurringVendorBillOccurrence}
  alias Backfill.Repo
  alias Backfill.Resources.Tenant
  alias Backfill.TenantContext
  alias Backfill.Workers.RecurringTemplateInstantiateWorker

  import Ecto.Query, only: [select: 3]

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    now = DateTime.utc_now()

    tenant_ids =
      Repo.with_cross_tenant_lookup(fn ->
        Tenant |> select([t], t.id) |> Repo.all()
      end)

    Enum.each(tenant_ids, &process_tenant(&1, now))

    :ok
  end

  defp process_tenant(tenant_id, now) do
    TenantContext.with(tenant_id, fn ->
      case Finance.list_due_recurring_templates(now, tenant: tenant_id, authorize?: false) do
        {:ok, templates} ->
          Logger.debug("Found #{length(templates)} due recurring templates", tenant_id: tenant_id)
          Enum.each(templates, &enqueue_template/1)

        {:error, reason} ->
          Logger.error("Failed to list due recurring templates",
            tenant_id: tenant_id,
            reason: inspect(reason)
          )
      end
    end)
  end

  defp enqueue_template(template) do
    args =
      case template.entity_type do
        type when type in [:invoice, "invoice"] ->
          RecurringInvoiceOccurrence.job_args(template)

        type when type in [:vendor_bill, "vendor_bill"] ->
          RecurringVendorBillOccurrence.job_args(template)
      end

    case RecurringTemplateInstantiateWorker.new(args, meta: %{tenant_id: template.tenant_id})
         |> Oban.insert() do
      {:ok, _job} ->
        :ok

      {:error, reason} ->
        Logger.error("Failed to enqueue recurring template instantiation",
          recurring_template_id: template.id,
          tenant_id: template.tenant_id,
          reason: inspect(reason)
        )
    end
  rescue
    error ->
      Logger.error("Failed to build recurring occurrence identity",
        recurring_template_id: template.id,
        tenant_id: template.tenant_id,
        reason: inspect(error)
      )

      :ok
  end
end
