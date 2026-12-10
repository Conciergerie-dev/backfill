# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.StatusTest do
  use Backfill.DataCase, async: true

  alias Backfill.Documents.Status
  alias Backfill.Domains.Import
  alias Backfill.TenantsFixtures

  defp upload(status), do: %{status: status}
  defp task(status, metadata \\ %{}), do: %{status: status, metadata: metadata}

  defp completed(kind, id, extra \\ %{}),
    do: %{
      "document_approval_completion" => %{
        "state" => Map.merge(%{"document_kind" => kind, "document_id" => id}, extra)
      }
    }

  test "an upload without a task is processing" do
    assert Status.classify(upload(:pending), nil).status == "processing"
    assert Status.classify(upload(:uploaded), nil).status == "processing"
  end

  test "a failed upload or extraction is failed" do
    assert Status.classify(upload(:failed), nil).status == "failed"

    assert Status.classify(upload(:committed), task(:open, %{"extraction_failed" => true})).status ==
             "failed"
  end

  test "an open task awaits review" do
    for status <- [:open, :in_progress, :snoozed] do
      assert Status.classify(upload(:committed), task(status)) ==
               %{status: "awaiting_review", record_type: nil, record_id: nil, proof: nil}
    end
  end

  test "a resolved task with a completion is approved with its record" do
    for kind <- ~w(invoice expense quote) do
      assert Status.classify(upload(:committed), task(:resolved, completed(kind, "rec-1"))) ==
               %{status: "approved", record_type: kind, record_id: "rec-1", proof: nil}
    end
  end

  test "a document that became a vendor bill reports its own proof" do
    receipt = completed("vendor_bill", "rec-1", %{"proof" => "receipt"})

    assert Status.classify(upload(:committed), task(:resolved, receipt)) ==
             %{
               status: "approved",
               record_type: "vendor_bill",
               record_id: "rec-1",
               proof: "receipt"
             }

    # Before the marker only invoices could become vendor bills.
    assert Status.classify(upload(:committed), task(:resolved, completed("vendor_bill", "rec-1"))).proof ==
             "invoice"
  end

  test "a dismissed task, or a resolved one without completion, is dismissed" do
    assert Status.classify(upload(:committed), task(:dismissed)).status == "dismissed"
    assert Status.classify(upload(:committed), task(:resolved)).status == "dismissed"
  end

  test "for_upload reads the upload's task" do
    tenant = TenantsFixtures.tenant_fixture()

    upload =
      Import.create_upload!(
        %{tenant_id: tenant.id, filename: "f.pdf", content_type: "application/pdf"},
        tenant: tenant.id,
        authorize?: false
      )

    assert Status.for_upload(tenant, upload).status == "processing"
  end
end
