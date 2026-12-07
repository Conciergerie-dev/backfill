# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.InvoiceWorkflowTest do
  use Backfill.DataCase, async: true

  import ExUnit.CaptureLog
  import Backfill.TenantsFixtures
  import Ecto.Query

  alias Ash
  alias Backfill.Inbound.Finance.{InvoiceReactor, InvoiceWorkflow, ReactorHelpers}
  alias Backfill.Provenance.{MutationContext, MutationEventContext}
  alias Backfill.Resources.Finance.Invoice

  alias Backfill.Resources.{
    CanonicalVersion,
    DocumentLine,
    QuarantineRecord,
    WorkflowExecution
  }

  alias Backfill.Repo

  require Ash.Query

  setup do
    tenant = tenant_fixture()

    connection =
      Ash.create!(
        Backfill.Resources.TenantConnection,
        %{
          connector: "test",
          connection_id: "test_#{System.unique_integer([:positive])}",
          label: "Test Connection",
          enabled: true,
          config: %{}
        },
        tenant: tenant.id
      )

    %{tenant: tenant, connection: connection}
  end

  test "persists canonical documents and versions", %{tenant: tenant, connection: connection} do
    params = %{"document_type" => "invoice", "payload" => base_payload(connection.id)}

    assert {:ok, result} = InvoiceWorkflow.process(tenant, params)
    assert result.document_type == "finance.invoice"

    Repo.with_tenant(tenant.id, fn ->
      version = Repo.get!(CanonicalVersion, result.document_version_id)
      assert version.latest
      assert version.payload_hash == result.payload_hash

      lines =
        DocumentLine
        |> where([l], l.version_id == ^version.id)
        |> Repo.all()

      assert length(lines) == 2

      executions =
        WorkflowExecution
        |> where([w], w.tenant_id == ^tenant.id)
        |> order_by([w], asc: w.inserted_at)
        |> Repo.all()

      assert Enum.map(executions, & &1.step) == ["reactor"]
    end)
  end

  test "is idempotent when the payload hash matches", %{tenant: tenant, connection: connection} do
    params = %{"document_type" => "invoice", "payload" => base_payload(connection.id)}

    assert {:ok, first} = InvoiceWorkflow.process(tenant, params)
    assert {:ok, second} = InvoiceWorkflow.process(tenant, params)

    assert first.document_id == second.document_id
    assert first.document_version_id == second.document_version_id

    Repo.with_tenant(tenant.id, fn ->
      assert CanonicalVersion
             |> where([version], version.document_id == ^first.document_id)
             |> Repo.aggregate(:count, :id) == 1
    end)
  end

  test "creates new version when payload changes", %{tenant: tenant, connection: connection} do
    params = %{"document_type" => "invoice", "payload" => base_payload(connection.id)}
    assert {:ok, first} = InvoiceWorkflow.process(tenant, params)

    updated =
      put_in(params, ["payload", "lines"], [
        %{"amount" => "200.00", "description" => "Subscription"}
      ])

    assert {:ok, second} = InvoiceWorkflow.process(tenant, updated)

    refute first.document_version_id == second.document_version_id

    Repo.with_tenant(tenant.id, fn ->
      assert CanonicalVersion
             |> where([version], version.document_id == ^first.document_id)
             |> Repo.aggregate(:count, :id) == 2

      first_version = Repo.get!(CanonicalVersion, first.document_version_id)
      second_version = Repo.get!(CanonicalVersion, second.document_version_id)

      assert second_version.version_type == :update
      assert second_version.parent_version_id == first_version.id
      assert latest_version(first.document_id).id == second.document_version_id
    end)
  end

  test "quarantines invalid payloads", %{tenant: tenant} do
    params = %{
      "document_type" => "invoice",
      "payload" => %{"document_date" => "2026-07-01"}
    }

    log =
      capture_log(fn ->
        assert {:error, {:invalid_payload, _errors, %{quarantine_id: quarantine_id}}} =
                 InvoiceWorkflow.process(tenant, params)

        record = Repo.with_tenant(tenant.id, fn -> Repo.get(QuarantineRecord, quarantine_id) end)
        assert %QuarantineRecord{} = record

        errors = Map.get(record.details, "errors") || Map.get(record.details, :errors)
        assert Map.get(errors, "invoice_id") || Map.get(errors, :invoice_id)
      end)

    assert log =~ "Quarantined inbound.invoice payload"
    assert log =~ "Invoice ID can't be blank"
  end

  test "quarantines an otherwise valid payload without a source accounting date", %{
    tenant: tenant,
    connection: connection
  } do
    payload = base_payload(connection.id) |> Map.drop(["document_date"])
    params = %{"document_type" => "invoice", "payload" => payload}

    assert {:error, {:invalid_payload, errors, %{quarantine_id: quarantine_id}}} =
             InvoiceWorkflow.process(tenant, params)

    assert errors.accounting_date == [
             "is required; provide one of document_date, effective_date, issued_at"
           ]

    Repo.with_tenant(tenant.id, fn ->
      assert %QuarantineRecord{reason: "invalid_payload"} =
               Repo.get!(QuarantineRecord, quarantine_id)

      refute Repo.exists?(from(i in Invoice, where: i.tenant_id == ^tenant.id))
    end)
  end

  test "date validation follows the reactor when a caller uses a custom workflow label", %{
    tenant: tenant,
    connection: connection
  } do
    payload = base_payload(connection.id) |> Map.drop(["document_date"])

    assert {:error, {:invalid_payload, errors}} =
             ReactorHelpers.process_with_reactor(
               InvoiceReactor,
               tenant,
               payload,
               "custom.finance.invoice",
               quarantine?: false
             )

    assert errors.accounting_date == [
             "is required; provide one of document_date, effective_date, issued_at"
           ]
  end

  test "registered writer rejects unstable line identity before canonical state", %{
    tenant: tenant,
    connection: connection
  } do
    context =
      MutationContext.for_system(tenant.id,
        executor_id: "invoice-test",
        executor_version: "v1",
        executor_digest: "sha256:invoice-test",
        idempotency_scope: "invoice-test",
        idempotency_key: "group-1"
      )

    event =
      MutationEventContext.new!(context,
        event_idempotency_scope: "#{context.idempotency_scope}:invoice",
        group_ordinal: 1,
        event_idempotency_key: "event-1"
      )

    assert {:error, {:processing_failed, detail}} =
             InvoiceWorkflow.process(
               tenant,
               %{"document_type" => "invoice", "payload" => base_payload(connection.id)},
               mutation_context: context,
               mutation_event: event,
               quarantine?: false
             )

    assert inspect(detail) =~ "invoice_line_key_missing"

    Repo.with_tenant(tenant.id, fn ->
      refute Repo.exists?(from(invoice in Invoice, where: invoice.tenant_id == ^tenant.id))
    end)
  end

  describe "post-creation mutations carry line items into the correction version" do
    test "update/3 preserves lines and payload lines", %{tenant: tenant, connection: connection} do
      params = %{"document_type" => "invoice", "payload" => base_payload(connection.id)}
      assert {:ok, created} = InvoiceWorkflow.process(tenant, params)

      invoice =
        Invoice
        |> Ash.Query.filter(id == ^created.document_id)
        |> Ash.read_one!(tenant: tenant.id, authorize?: false)

      assert {:ok, _updated} =
               InvoiceWorkflow.update(invoice, %{document_number: "UPDATED-1"}, tenant: tenant.id)

      Repo.with_tenant(tenant.id, fn ->
        latest = latest_version(created.document_id)

        # A new correction version is created for the mutation...
        refute latest.id == created.document_version_id
        assert latest.version_type == :correction

        # ...and it MUST carry the original line items forward. Without the
        # carry-forward, the policy engine would regenerate the journal entry from
        # zero lines and the document's lines would disappear from later reads.
        assert version_line_count(latest.id) == 2
        assert length(latest.payload["lines"] || []) == 2
      end)
    end

    test "mark_paid/2 (confirm) preserves lines and payload lines", %{
      tenant: tenant,
      connection: connection
    } do
      params = %{"document_type" => "invoice", "payload" => base_payload(connection.id)}
      assert {:ok, created} = InvoiceWorkflow.process(tenant, params)

      invoice =
        Invoice
        |> Ash.Query.filter(id == ^created.document_id)
        |> Ash.read_one!(tenant: tenant.id, authorize?: false)

      assert {:ok, _updated} = InvoiceWorkflow.mark_paid(invoice, tenant: tenant.id)

      Repo.with_tenant(tenant.id, fn ->
        latest = latest_version(created.document_id)

        assert version_line_count(latest.id) == 2
        assert length(latest.payload["lines"] || []) == 2
      end)
    end
  end

  defp latest_version(document_id) do
    CanonicalVersion
    |> where([v], v.document_id == ^document_id and v.latest)
    |> Repo.one()
  end

  defp version_line_count(version_id) do
    DocumentLine
    |> where([l], l.version_id == ^version_id)
    |> Repo.aggregate(:count, :id)
  end

  defp base_payload(connection_id) do
    %{
      "invoice_id" => "inv_#{System.unique_integer()}",
      "connection_id" => connection_id,
      "currency" => "USD",
      "total_amount" => "120.00",
      "document_date" => "2026-07-01",
      "lines" => [
        %{"amount" => "100.00", "description" => "Subscription", "sku" => "sku_1"},
        %{"amount" => "20.00", "description" => "Tax", "sku" => "sku_tax"}
      ]
    }
  end
end
