# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.QuoteWorkflowAuthorizationTest do
  use Backfill.DataCase, async: true
  use Oban.Testing, repo: Backfill.Repo

  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.ApiClientsFixtures
  alias Backfill.Domains.{Document, Finance, Ledger, Procurement}
  alias Backfill.Inbound.Finance.QuoteWorkflow
  alias Backfill.Quarantine
  alias Backfill.Resources.{CanonicalVersion, DocumentLine, QuarantineRecord}
  alias Backfill.Resources.Finance.Quote
  alias Backfill.Workers.AuditLogWorker

  setup do
    {user, tenant, _membership, actor} = AccountsFixtures.member_fixture()

    quote =
      Procurement.create_canonical_quote!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "quote-#{System.unique_integer([:positive])}",
          currency: "USD",
          total_amount: "100.00",
          status: :draft
        },
        tenant: tenant.id,
        actor: actor
      )

    %{tenant: tenant, user: user, actor: actor, quote: quote}
  end

  test "all user entry points reject missing actors before mutation or quarantine", context do
    for opts <- [[], [actor: nil], [actor: %{}], [actor: Actor.system()]] do
      assert_denied(context, opts, :quote_actor_required)
    end
  end

  test "all user entry points reject another tenant's actor", context do
    actor = %{context.actor | tenant: %{id: Ecto.UUID.generate()}}
    assert_denied(context, [actor: actor], :quote_actor_tenant_mismatch)
  end

  test "an explicit tenant option cannot redirect an authorized mutation", context do
    assert_denied(
      context,
      [actor: context.actor, tenant: Ecto.UUID.generate()],
      :quote_actor_tenant_mismatch
    )
  end

  test "caller attributes cannot create or move a quote into another tenant", context do
    other_tenant_id = Ecto.UUID.generate()

    customer =
      Finance.create_canonical_customer!(
        %{
          tenant_id: context.tenant.id,
          canonical: %{
            "source_system" => "manual",
            "source_id" => Ecto.UUID.generate(),
            "name" => "Quote Customer"
          }
        },
        tenant: context.tenant.id,
        actor: context.actor
      )

    for key_format <- [:atoms, :strings, :mixed] do
      attrs = %{
        tenant_id: other_tenant_id,
        source_system: "api",
        source_id: "api-quote-#{System.unique_integer([:positive])}",
        customer_id: customer.name,
        currency: "USD",
        total_amount: "100.00"
      }

      attrs =
        case key_format do
          :atoms -> attrs
          :strings -> Map.new(attrs, fn {key, value} -> {Atom.to_string(key), value} end)
          :mixed -> Map.put(attrs, "tenant_id", other_tenant_id)
        end

      assert {:ok, created} = QuoteWorkflow.create(context.tenant, attrs, actor: context.actor)
      assert created.tenant_id == context.tenant.id
      assert created.customer_id == customer.id

      for tenant_attrs <- [%{tenant_id: other_tenant_id}, %{"tenant_id" => other_tenant_id}] do
        assert {:error, _error} =
                 QuoteWorkflow.update(created, tenant_attrs, actor: context.actor)
      end

      reloaded = Procurement.get_canonical_quote!(created.id, tenant: context.tenant.id)
      assert reloaded.tenant_id == context.tenant.id
    end
  end

  test "all user entry points reject actors without finance write permission", context do
    api_actor =
      Actor.for_api_client(context.tenant,
        api_client_id: Ecto.UUID.generate(),
        scopes: ["finance:read"]
      )

    for actor <- [%{context.actor | role: :viewer}, api_actor] do
      assert_denied(context, [actor: actor, authorize?: false], :quote_forbidden)
    end
  end

  for principal <- [:user, :api_client] do
    @tag principal: principal
    test "attributes authorized #{principal} workflow mutations", context do
      {actor, actor_type, actor_id} =
        case context.principal do
          :user ->
            {context.actor, "user", context.user.id}

          :api_client ->
            client = ApiClientsFixtures.api_client_fixture(%{tenant: context.tenant})

            actor =
              Actor.for_api_client(context.tenant,
                api_client_id: client.id,
                api_client_name: client.name,
                scopes: client.scopes
              )

            {actor, "api_client", client.id}
        end

      assert {:ok, result} =
               QuoteWorkflow.process(context.tenant, payload(), actor: actor)

      assert_enqueued(
        worker: AuditLogWorker,
        args: %{
          action: "quote.ingest",
          resource_id: result.document_id,
          actor_type: actor_type,
          actor_id: actor_id
        }
      )

      assert {:ok, created} =
               QuoteWorkflow.create(
                 context.tenant,
                 %{
                   source_system: "api",
                   source_id: "api-quote-#{System.unique_integer([:positive])}",
                   currency: "USD",
                   total_amount: "100.00",
                   issued_at: ~U[2026-01-15 12:00:00Z],
                   status: :draft
                 },
                 actor: actor
               )

      assert_enqueued(
        worker: AuditLogWorker,
        args: %{resource_id: created.id, actor_type: actor_type, actor_id: actor_id}
      )

      assert {:ok, updated} =
               QuoteWorkflow.update(created, %{description: "Authorized edit"}, actor: actor)

      assert updated.description == "Authorized edit"

      assert_enqueued(
        worker: AuditLogWorker,
        args: %{
          action: "quote.update",
          resource_id: created.id,
          actor_type: actor_type,
          actor_id: actor_id
        }
      )

      assert {:ok, :deleted} = QuoteWorkflow.delete(updated, actor: actor)

      assert_enqueued(
        worker: AuditLogWorker,
        args: %{
          action: "quote.destroy",
          resource_id: created.id,
          actor_type: actor_type,
          actor_id: actor_id
        }
      )
    end
  end

  test "quarantine retries retain their initiating actor and reject actorless execution",
       context do
    assert {:ok, record} =
             Quarantine.create(%{
               workflow: "inbound.quote",
               reason: "invalid_payload",
               tenant_id: context.tenant.id,
               payload: payload()
             })

    initial_count = mutation_counts(context.tenant.id)[Quote]
    assert {:error, :quote_actor_required} = Quarantine.retry!(record)
    assert mutation_counts(context.tenant.id)[Quote] == initial_count

    assert {:ok, result} = Quarantine.retry!(record, actor: context.actor)

    assert_enqueued(
      worker: AuditLogWorker,
      args: %{
        action: "quote.ingest",
        resource_id: result.document_id,
        actor_type: "user",
        actor_id: context.user.id
      }
    )
  end

  test "an authorized actor voids an approved quote without deleting it", context do
    assert {:ok, quote} =
             QuoteWorkflow.create(
               context.tenant,
               %{
                 source_system: "manual",
                 source_id: "approved-quote-#{System.unique_integer([:positive])}",
                 currency: "USD",
                 total_amount: "100.00",
                 status: "open",
                 approval_status: "approved"
               },
               actor: context.actor
             )

    assert {:ok, :voided} = QuoteWorkflow.delete(quote, actor: context.actor)
    reloaded = Procurement.get_canonical_quote!(quote.id, tenant: context.tenant.id)
    assert reloaded.status == :void
    assert reloaded.approval_status == :void

    assert_enqueued(
      worker: AuditLogWorker,
      args: %{
        action: "quote.void",
        resource_id: quote.id,
        actor_type: "user",
        actor_id: context.user.id
      }
    )
  end

  test "an authorized quote void reverses an existing posting without changing its lines",
       context do
    assert {:ok, quote} =
             QuoteWorkflow.create(
               context.tenant,
               %{
                 source_system: "manual",
                 source_id: "posted-quote-#{System.unique_integer([:positive])}",
                 currency: "USD",
                 total_amount: "100.00",
                 status: "open",
                 approval_status: "approved"
               },
               actor: context.actor
             )

    [receivable, revenue] =
      for {name, type} <- [{"Receivable", "asset"}, {"Revenue", "revenue"}] do
        Ledger.create_canonical_account!(
          %{
            tenant_id: context.tenant.id,
            source_system: "manual",
            source_id: Ecto.UUID.generate(),
            name: name,
            type: type
          },
          tenant: context.tenant.id,
          actor: context.actor
        )
      end

    entry =
      Ledger.create_journal_entry!(
        %{
          tenant_id: context.tenant.id,
          canonical_document_id: quote.id,
          entry_date: ~D[2026-01-15],
          currency: "USD",
          status: :posted,
          approval_status: :approved,
          lines: [
            %{
              tenant_id: context.tenant.id,
              line_number: 1,
              account_id: receivable.id,
              debit_amount: "100.00"
            },
            %{
              tenant_id: context.tenant.id,
              line_number: 2,
              account_id: revenue.id,
              credit_amount: "100.00"
            }
          ]
        },
        tenant: context.tenant.id,
        actor: context.actor,
        load: [:lines]
      )

    assert {:ok, :voided} = QuoteWorkflow.delete(quote, actor: context.actor)
    reloaded = Procurement.get_canonical_quote!(quote.id, tenant: context.tenant.id)
    assert reloaded.status == :void
    assert reloaded.approval_status == :void

    assert [%{version_type: :tombstone} = tombstone] =
             Document.list_document_versions!(quote.id, tenant: context.tenant.id)

    entries =
      Ledger.list_journal_entries!(
        query: [filter: [canonical_document_id: quote.id]],
        tenant: context.tenant.id,
        load: [:lines]
      )

    assert length(entries) == 2
    original = Enum.find(entries, &(&1.id == entry.id))
    reversal = Enum.find(entries, &(&1.reverses_entry_id == entry.id))
    assert original.status == :reversed
    assert original.reverses_entry_id == nil
    assert Enum.sort_by(original.lines, & &1.id) == Enum.sort_by(entry.lines, & &1.id)
    assert reversal.status == :posted
    assert reversal.canonical_document_version_id == tombstone.id
    assert length(reversal.lines) == length(entry.lines)

    for original_line <- entry.lines do
      reversed_line = Enum.find(reversal.lines, &(&1.account_id == original_line.account_id))
      assert reversed_line.debit_amount == original_line.credit_amount
      assert reversed_line.credit_amount == original_line.debit_amount
    end
  end

  defp assert_denied(context, opts, reason) do
    before_counts = mutation_counts(context.tenant.id)

    assert {:error, ^reason} = QuoteWorkflow.process(context.tenant, %{}, opts)
    assert {:error, ^reason} = QuoteWorkflow.create(context.tenant, %{}, opts)

    assert {:error, ^reason} =
             QuoteWorkflow.update(context.quote, %{description: "Forbidden edit"}, opts)

    assert {:error, ^reason} = QuoteWorkflow.delete(context.quote, opts)
    assert mutation_counts(context.tenant.id) == before_counts
    reloaded = Procurement.get_canonical_quote!(context.quote.id, tenant: context.tenant.id)
    assert reloaded.description == nil
  end

  defp mutation_counts(tenant_id) do
    Repo.with_tenant(tenant_id, fn ->
      for resource <- [Quote, CanonicalVersion, DocumentLine, QuarantineRecord, Oban.Job],
          into: %{} do
        {resource, Repo.aggregate(resource, :count)}
      end
    end)
  end

  defp payload do
    %{
      "quote_id" => "quote-#{System.unique_integer([:positive])}",
      "source_system" => "manual",
      "currency" => "USD",
      "total_amount" => "100.00",
      "status" => "draft",
      "issued_at" => "2026-01-15T12:00:00Z",
      "lines" => [%{"description" => "Service", "amount" => "100.00"}]
    }
  end
end
