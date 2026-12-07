# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Webhooks.Events do
  @moduledoc """
  Defines outbound webhook event keys and helpers for payloads and idempotency.
  """

  @event_keys [
    "canonical_version.created",
    "canonical_version.latest_changed",
    "journal_entry.posted",
    "quarantine_record.created"
  ]

  def event_keys, do: @event_keys

  def canonical_version_payload(version) do
    %{
      tenant_id: version.tenant_id,
      canonical_version_id: version.id,
      canonical_mutation_id: Map.get(version, :mutation_id),
      document_id: version.document_id,
      document_type: version.document_type,
      version_type: version.version_type,
      status: version.status,
      latest: version.latest
    }
  end

  def journal_entry_payload(entry) do
    %{
      tenant_id: entry.tenant_id,
      journal_entry_id: entry.id,
      canonical_document_id: entry.canonical_document_id,
      canonical_version_id: entry.canonical_document_version_id,
      policy_id: entry.policy_id,
      entry_date: entry.entry_date,
      status: entry.status
    }
  end

  def quarantine_record_payload(record) do
    %{
      tenant_id: record.tenant_id,
      quarantine_record_id: record.id,
      workflow: record.workflow,
      reason: record.reason,
      import_job_id: record.import_job_id
    }
  end

  def idempotency_key("canonical_version.created", version), do: "version:#{version.id}"
  def idempotency_key("canonical_version.latest_changed", version), do: "latest:#{version.id}"
  def idempotency_key("journal_entry.posted", entry), do: "journal_entry:#{entry.id}"
  def idempotency_key("quarantine_record.created", record), do: "quarantine:#{record.id}"
end
