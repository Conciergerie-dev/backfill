# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.RecurringTemplateInstantiateWorker do
  @moduledoc """
  Instantiates one due recurring invoice or vendor bill template.
  """
  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    tags: ["recurring_templates"],
    unique: [period: 60, fields: [:worker, :args]]

  require Logger

  alias Backfill.Domains.Finance
  alias Backfill.Domains.Platform
  alias Backfill.Inbound.Finance.{InvoiceWorkflow, VendorBillWorkflow}
  alias Backfill.Resources.Finance.RecurringTemplate

  @expected_non_notifying_failures [
    :recurring_invoice_occurrence_stale,
    :recurring_invoice_template_changed,
    :recurring_invoice_occurrence_identity_invalid,
    :recurring_invoice_pre_v1_retired,
    :recurring_template_legacy_identity_orphaned,
    :recurring_vendor_bill_registry_dependency_blocked,
    :recurring_vendor_bill_occurrence_identity_invalid,
    :recurring_vendor_bill_pre_v1_retired
  ]

  @vendor_bill_lane "vendor_bill_legacy_unsupported"

  @impl Oban.Worker
  def perform(%Oban.Job{
        args:
          %{
            "entity_type" => "vendor_bill",
            "schema_version" => 1,
            "scheduled_at" => _scheduled_at,
            "template_id" => template_id,
            "tenant_id" => tenant_id
          } = args,
        attempt: attempt
      }) do
    with {:ok, tenant} <- Platform.get_tenant(tenant_id, tenant: tenant_id, authorize?: false),
         {:ok, _result} <- VendorBillWorkflow.process_recurring_occurrence(tenant, args) do
      :ok
    else
      {:error, :provenance_resource_not_registered} ->
        handle_failure(
          tenant_id,
          template_id,
          :recurring_vendor_bill_registry_dependency_blocked,
          attempt
        )

      {:error, reason} ->
        handle_failure(tenant_id, template_id, reason, attempt)
    end
  end

  def perform(%Oban.Job{
        args:
          %{
            "schema_version" => 1,
            "scheduled_at" => _scheduled_at,
            "template_id" => template_id,
            "tenant_id" => tenant_id
          } = args,
        attempt: attempt
      }) do
    with {:ok, tenant} <- Platform.get_tenant(tenant_id, tenant: tenant_id, authorize?: false),
         {:ok, _result} <- InvoiceWorkflow.process_recurring_occurrence(tenant, args) do
      :ok
    else
      {:error, reason} ->
        handle_failure(tenant_id, template_id, reason, attempt)
    end
  end

  def perform(%Oban.Job{
        args: %{
          "entity_type" => "vendor_bill",
          "schema_version" => _schema_version,
          "template_id" => template_id,
          "tenant_id" => tenant_id
        },
        attempt: attempt
      }) do
    handle_failure(
      tenant_id,
      template_id,
      :recurring_vendor_bill_occurrence_identity_invalid,
      attempt
    )
  end

  def perform(%Oban.Job{
        args: %{
          "schema_version" => _schema_version,
          "template_id" => template_id,
          "tenant_id" => tenant_id
        },
        attempt: attempt
      }) do
    handle_failure(
      tenant_id,
      template_id,
      :recurring_invoice_occurrence_identity_invalid,
      attempt
    )
  end

  def perform(%Oban.Job{
        args:
          %{
            "execution_lane" => @vendor_bill_lane,
            "template_id" => template_id,
            "tenant_id" => tenant_id
          } = args,
        attempt: attempt
      })
      when map_size(args) == 3 do
    handle_failure(
      tenant_id,
      template_id,
      :recurring_vendor_bill_pre_v1_retired,
      attempt
    )
  end

  def perform(%Oban.Job{
        args: %{"template_id" => template_id, "tenant_id" => tenant_id} = args,
        attempt: attempt
      })
      when map_size(args) == 2 do
    with {:ok, tenant} <- Platform.get_tenant(tenant_id, tenant: tenant_id, authorize?: false),
         {:ok, %RecurringTemplate{} = template} <-
           Finance.get_recurring_template(template_id, tenant: tenant_id, authorize?: false) do
      instantiate_queued_legacy_template(tenant, template, attempt)
    else
      {:ok, nil} ->
        handle_failure(
          tenant_id,
          template_id,
          :recurring_template_legacy_identity_orphaned,
          attempt
        )

      {:error, reason} ->
        handle_failure(tenant_id, template_id, reason, attempt)
    end
  end

  def perform(%Oban.Job{args: %{"schema_version" => _schema_version}}),
    do: {:error, :recurring_invoice_occurrence_identity_invalid}

  def perform(%Oban.Job{}),
    do: {:error, :recurring_template_job_identity_invalid}

  defp instantiate_queued_legacy_template(_tenant, template, attempt) do
    case template.entity_type do
      type when type in [:vendor_bill, "vendor_bill"] ->
        handle_failure(
          template.tenant_id,
          template.id,
          :recurring_vendor_bill_pre_v1_retired,
          attempt
        )

      type when type in [:invoice, "invoice"] ->
        handle_failure(
          template.tenant_id,
          template.id,
          :recurring_invoice_pre_v1_retired,
          attempt
        )

      _other ->
        handle_failure(
          template.tenant_id,
          template.id,
          :recurring_template_legacy_identity_orphaned,
          attempt
        )
    end
  end

  defp notify_instantiation_failure(_tenant_id, _template_id, reason, _attempt)
       when reason in @expected_non_notifying_failures,
       do: :ok

  defp notify_instantiation_failure(tenant_id, template_id, reason, attempt)
       when attempt in [nil, 1] do
    case Finance.get_recurring_template(template_id, tenant: tenant_id, authorize?: false) do
      {:ok, %RecurringTemplate{} = template} ->
        Backfill.Notifications.notify_admins!(tenant_id, %{
          type: :recurring_template_failed,
          title: "Recurring template failed: #{template.name}",
          body:
            "Backfill could not create the next #{format_entity_type(template.entity_type)} from this recurring template.",
          severity: :warning,
          link: "/recurring-templates",
          metadata: %{
            recurring_template_id: template.id,
            recurring_template_name: template.name,
            entity_type: to_string(template.entity_type),
            reason: inspect(reason)
          }
        })

        :ok

      _ ->
        :ok
    end
  end

  defp notify_instantiation_failure(_tenant_id, _template_id, _reason, _attempt), do: :ok

  defp handle_failure(tenant_id, template_id, reason, attempt) do
    Logger.error("Recurring template instantiation failed",
      recurring_template_id: template_id,
      tenant_id: tenant_id,
      reason: inspect(reason)
    )

    notify_instantiation_failure(tenant_id, template_id, reason, attempt)

    {:error, reason}
  end

  defp format_entity_type(entity_type) when entity_type in [:vendor_bill, "vendor_bill"],
    do: "vendor bill"

  defp format_entity_type(_entity_type), do: "invoice"
end
