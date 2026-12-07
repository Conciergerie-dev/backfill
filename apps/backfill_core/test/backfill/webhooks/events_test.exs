# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Webhooks.EventsTest do
  use ExUnit.Case, async: true

  alias Backfill.Webhooks.Events

  describe "event_keys/0" do
    test "returns list of valid event keys" do
      keys = Events.event_keys()

      assert is_list(keys)
      assert "canonical_version.created" in keys
      assert "canonical_version.latest_changed" in keys
      assert "journal_entry.posted" in keys
      assert "quarantine_record.created" in keys
    end

    test "returns exactly 4 event keys" do
      assert length(Events.event_keys()) == 4
    end
  end

  describe "canonical_version_payload/1" do
    test "extracts version fields into payload map" do
      version = %{
        tenant_id: "tenant-123",
        id: "version-456",
        document_id: "doc-789",
        document_type: "invoice",
        version_type: "initial",
        status: "active",
        latest: true
      }

      payload = Events.canonical_version_payload(version)

      assert payload.tenant_id == "tenant-123"
      assert payload.canonical_version_id == "version-456"
      assert payload.canonical_mutation_id == nil
      assert payload.document_id == "doc-789"
      assert payload.document_type == "invoice"
      assert payload.version_type == "initial"
      assert payload.status == "active"
      assert payload.latest == true
    end
  end

  describe "journal_entry_payload/1" do
    test "extracts entry fields into payload map" do
      entry = %{
        tenant_id: "tenant-123",
        id: "entry-456",
        canonical_document_id: "doc-789",
        canonical_document_version_id: "ver-012",
        policy_id: "policy-345",
        entry_date: ~D[2026-01-15],
        status: "posted"
      }

      payload = Events.journal_entry_payload(entry)

      assert payload.tenant_id == "tenant-123"
      assert payload.journal_entry_id == "entry-456"
      assert payload.canonical_document_id == "doc-789"
      assert payload.canonical_version_id == "ver-012"
      assert payload.policy_id == "policy-345"
      assert payload.entry_date == ~D[2026-01-15]
      assert payload.status == "posted"
    end
  end

  describe "quarantine_record_payload/1" do
    test "extracts record fields into payload map" do
      record = %{
        tenant_id: "tenant-123",
        id: "qr-456",
        workflow: "stripe_import",
        reason: "duplicate_detected",
        import_job_id: "job-789"
      }

      payload = Events.quarantine_record_payload(record)

      assert payload.tenant_id == "tenant-123"
      assert payload.quarantine_record_id == "qr-456"
      assert payload.workflow == "stripe_import"
      assert payload.reason == "duplicate_detected"
      assert payload.import_job_id == "job-789"
    end
  end

  describe "idempotency_key/2" do
    test "generates key for canonical_version.created" do
      version = %{id: "v-123"}
      assert Events.idempotency_key("canonical_version.created", version) == "version:v-123"
    end

    test "generates key for canonical_version.latest_changed" do
      version = %{id: "v-456"}

      assert Events.idempotency_key("canonical_version.latest_changed", version) ==
               "latest:v-456"
    end

    test "generates key for journal_entry.posted" do
      entry = %{id: "je-789"}
      assert Events.idempotency_key("journal_entry.posted", entry) == "journal_entry:je-789"
    end

    test "generates key for quarantine_record.created" do
      record = %{id: "qr-012"}

      assert Events.idempotency_key("quarantine_record.created", record) ==
               "quarantine:qr-012"
    end
  end
end
