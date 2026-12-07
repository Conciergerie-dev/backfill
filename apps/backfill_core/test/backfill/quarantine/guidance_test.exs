# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Quarantine.GuidanceTest do
  use ExUnit.Case, async: true

  alias Backfill.Quarantine.Guidance

  describe "category/2" do
    test "classifies known workflow families" do
      assert Guidance.category("stripe.invoice", "ingestion_failed") == "Sync error"
      assert Guidance.category("import.invoices", "import_failed") == "Import error"
      assert Guidance.category("inbound.invoice", "invalid_payload") == "Import error"
      assert Guidance.category("policy_engine.invoice", "late_data") == "Posting held"
      assert Guidance.category("extension_event", "handler_error") == "Extension error"
    end

    test "classifies late data as posting held regardless of workflow" do
      assert Guidance.category("stripe.invoice", "late_data") == "Posting held"
    end

    test "falls back for unknown workflow shapes" do
      assert Guidance.category("unknown_workflow", "custom_failure") == "Processing error"
    end
  end

  describe "explanation/2" do
    test "returns reason-specific copy for known reasons" do
      assert Guidance.explanation("invalid_payload", %{}) =~
               "missing required information"

      assert Guidance.explanation("import_failed", %{}) ==
               "Backfill could not import this record from the source system."

      assert Guidance.explanation("handler_error", %{}) ==
               "An extension received this event but failed while handling it."
    end

    test "includes late-data timestamps when present" do
      explanation =
        Guidance.explanation("late_data", %{
          "incoming_recorded_at" => "2026-07-01T10:00:00Z",
          "latest_recorded_at" => "2026-07-02T10:00:00Z"
        })

      assert explanation =~ "recorded at 2026-07-01T10:00:00Z"
      assert explanation =~ "recorded at 2026-07-02T10:00:00Z"
      assert explanation =~ "was held so it would not overwrite posted entries"
    end

    test "falls back for unknown reasons" do
      assert Guidance.explanation("connector_timeout", %{}) ==
               "Backfill could not finish processing this item because of connector timeout. Review the details before resolving it."
    end
  end

  describe "suggested_action/3" do
    test "returns reason-specific next steps" do
      assert Guidance.suggested_action("inbound.invoice", "invalid_payload", false) ==
               "Fix the highlighted fields and resubmit, or correct the record in the source system and re-sync."

      assert Guidance.suggested_action("import.invoices", "import_failed", false) ==
               "Correct the record in the source system and re-run the import. Automatic retry is not available for imports."

      assert Guidance.suggested_action("policy_engine.invoice", "late_data", false) ==
               "Review the posted version of this document. If it is correct, resolve this item; if the held data should apply, adjust the document manually."

      assert Guidance.suggested_action("extension_event", "handler_error", false) ==
               "The extension that handles this event failed. Retry is not available; check the extension's configuration."
    end

    test "uses retry-oriented copy for retryable processing failures" do
      assert Guidance.suggested_action("inbound.invoice", "persistence_failed", true) =~
               "Retry this item"

      assert Guidance.suggested_action("extension_event", "processing_error", false) =~
               "Automatic retry is not available"
    end

    test "falls back for unknown reasons" do
      assert Guidance.suggested_action("inbound.invoice", "connector_timeout", true) =~
               "Retry this item"

      assert Guidance.suggested_action("unknown_workflow", "connector_timeout", false) =~
               "Automatic retry is not available"
    end
  end
end
