# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.OpeningBalanceConcurrencyTest do
  use ExUnit.Case, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query

  alias Backfill.Domains.{Finance, Ledger}
  alias Backfill.Finance.OpeningBalanceService
  alias Backfill.Repo

  alias Backfill.Resources.{
    CanonicalMutation,
    CanonicalVersion,
    LedgerMutationGroup
  }

  alias Backfill.Resources.Finance.{Invoice, JournalEntry, JournalEntryLine}
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords
  alias Backfill.Workers.RunPoliciesWorker
  alias Ecto.Adapters.SQL.Sandbox

  setup do
    :ok = Sandbox.mode(Repo, :auto)
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})

    opening_account =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "fixture",
          source_id: "opening-balance-equity",
          name: "Opening Balance Equity",
          type: "equity",
          slot: "opening_balance_equity",
          active: true
        },
        tenant: tenant.id
      )

    customer =
      Finance.create_canonical_customer!(
        %{
          tenant_id: tenant.id,
          canonical: %{
            "source_system" => "manual",
            "source_id" => "concurrent-opening-customer",
            "name" => "Concurrent Opening Customer",
            "currency" => "USD"
          }
        },
        tenant: tenant.id
      )

    on_exit(fn ->
      :ok = Sandbox.mode(Repo, :auto)
      cleanup_tenant(tenant.id)
      :ok = Sandbox.mode(Repo, :manual)
    end)

    %{customer: customer, opening_account: opening_account, tenant: tenant}
  end

  test "concurrent retries produce one document, one mutation, one policy, and one journal", %{
    customer: customer,
    opening_account: opening_account,
    tenant: tenant
  } do
    results =
      1..2
      |> Task.async_stream(
        fn _index ->
          OpeningBalanceService.create_customer_opening_balance(
            tenant.id,
            customer.id,
            "725.00",
            ~D[2026-05-01],
            "USD"
          )
        end,
        max_concurrency: 2,
        ordered: false,
        timeout: 30_000
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.all?(results, &match?({:ok, %Invoice{}}, &1))

    assert results |> Enum.map(fn {:ok, invoice} -> invoice.id end) |> Enum.uniq() |> length() ==
             1

    [invoice] =
      Invoice
      |> Ash.read!(tenant: tenant.id, authorize?: false)
      |> Enum.filter(&(&1.customer_id == customer.id))

    assert tenant_document_count(CanonicalMutation, tenant.id, invoice.id) == 1
    assert tenant_document_count(CanonicalVersion, tenant.id, invoice.id) == 1
    assert tenant_count(LedgerMutationGroup, tenant.id) == 1

    [version] = TenantRecords.all(tenant.id, where(CanonicalVersion, document_id: ^invoice.id))

    [policy_job] =
      all_enqueued(worker: RunPoliciesWorker)
      |> Enum.filter(&(&1.args["version_id"] == version.id))

    assert :ok = perform_job(RunPoliciesWorker, policy_job.args)
    assert :ok = perform_job(RunPoliciesWorker, policy_job.args)

    assert [journal_entry] = Ash.read!(JournalEntry, tenant: tenant.id, authorize?: false)

    journal_lines =
      JournalEntryLine
      |> Ash.read!(tenant: tenant.id, authorize?: false)
      |> Enum.filter(&(&1.journal_entry_id == journal_entry.id))

    assert length(journal_lines) == 2
    assert Enum.any?(journal_lines, &(&1.account_id == opening_account.id))

    assert Enum.all?(journal_lines, fn line ->
             match?({:ok, _account_id}, Ecto.UUID.cast(line.account_id))
           end)
  end

  defp tenant_document_count(resource, tenant_id, document_id) do
    TenantRecords.count(tenant_id, where(resource, document_id: ^document_id))
  end

  defp tenant_count(resource, tenant_id), do: TenantRecords.count(tenant_id, resource)

  defp cleanup_tenant(tenant_id) do
    Repo.delete_all(
      from(job in Oban.Job,
        where: fragment("?->>'tenant_id' = ?", job.args, ^tenant_id)
      )
    )

    Repo.with_tenant(tenant_id, fn ->
      Repo.query!("DELETE FROM tenants WHERE id = $1", [Ecto.UUID.dump!(tenant_id)])
    end)

    :ok
  end
end
