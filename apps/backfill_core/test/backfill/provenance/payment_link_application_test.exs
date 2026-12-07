# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.PaymentLinkApplicationTest do
  use ExUnit.Case, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query

  require Ash.Query

  alias Backfill.Accounts.User
  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Documents.Versioning
  alias Backfill.Domains.Finance
  alias Backfill.Extensions.PaymentLinks

  alias Backfill.Extensions.PaymentLinks.{
    CheckoutAuthority,
    CheckoutSession,
    Schema,
    Webhook
  }

  alias Backfill.Inbound.Finance.PaymentWorkflow
  alias Backfill.Provenance.{MutationContext, ResourcePropagation, StoredIntegrity}
  alias Backfill.Repo

  alias Backfill.Resources.{
    CanonicalMutation,
    CanonicalVersion,
    DocumentEdge,
    LedgerMutationGroup
  }

  alias Backfill.Resources.Finance.{Account, Invoice, JournalEntry, Payment}
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords
  alias Ecto.Adapters.SQL.Sandbox

  setup do
    :ok = Sandbox.mode(Repo, :auto)
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})

    {user, tenant, tenant_user} =
      AccountsFixtures.user_with_tenant_fixture(%{
        email: "payment-link-#{Ecto.UUID.generate()}@example.test",
        tenant: tenant
      })

    on_exit(fn ->
      :ok = Sandbox.mode(Repo, :auto)
      cleanup_fixture(tenant.id, user.id)
      :ok = Sandbox.mode(Repo, :manual)
    end)

    customer = customer!(tenant)

    %{
      actor: Actor.new(user, tenant, tenant_user),
      account: account_by_slot!(tenant.id, "cash"),
      customer: customer,
      tenant: tenant
    }
  end

  test "signed completion applies one Payment root and Invoice child exactly once", context do
    invoice = invoice!(context, "payment-link-complete")
    payment_intent = "pi_#{Ecto.UUID.generate()}"
    payment = payment!(context, payment_intent)
    sidecar = checkout!(context, invoice, "cs_complete", payment_intent)
    event = completed_event(context, sidecar, payment_intent, "evt_complete")
    raw = Jason.encode!(event)
    timestamp = System.system_time(:second)

    assert {:ok, %{replay?: false, effect: first}} =
             Webhook.process_verified(event, raw, timestamp)

    assert first["document_id"] == payment.id
    assert first["mutation_group_id"]
    assert first["mutation_id"]

    updated_payment = TenantRecords.get!(context.tenant.id, Payment, payment.id)
    updated_invoice = TenantRecords.get!(context.tenant.id, Invoice, invoice.id)
    assert updated_payment.invoice_id == invoice.id
    assert updated_invoice.payment_status == :paid
    assert Decimal.eq?(updated_invoice.amount_paid, Decimal.new("100"))
    assert Decimal.eq?(updated_invoice.balance_due, Decimal.new("0"))

    assert [%DocumentEdge{target_document_id: invoice_id}] =
             DocumentEdge
             |> where(
               [edge],
               edge.tenant_id == ^context.tenant.id and edge.source_document_id == ^payment.id
             )
             |> then(&TenantRecords.all(context.tenant.id, &1))

    assert invoice_id == invoice.id

    versions = TenantRecords.count(context.tenant.id, CanonicalVersion)
    mutations = TenantRecords.count(context.tenant.id, CanonicalMutation)

    assert {:ok, %{replay?: true, effect: ^first}} =
             Webhook.process_verified(event, raw, timestamp)

    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == versions
    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == mutations

    tampered = put_in(event, ["data", "object", "amount_total"], 9_999)

    assert {:error, :payment_link_amount_mismatch} =
             Webhook.process_verified(tampered, Jason.encode!(tampered), timestamp)
  end

  test "partial failure rolls back every canonical effect and retry completes", context do
    invoice = invoice!(context, "payment-link-rollback")
    payment_intent = "pi_#{Ecto.UUID.generate()}"
    payment = payment!(context, payment_intent)
    sidecar = checkout!(context, invoice, "cs_rollback", payment_intent)
    event = completed_event(context, sidecar, payment_intent, "evt_rollback")
    raw = Jason.encode!(event)
    timestamp = System.system_time(:second)
    baseline_versions = TenantRecords.count(context.tenant.id, CanonicalVersion)
    baseline_mutations = TenantRecords.count(context.tenant.id, CanonicalMutation)
    baseline_groups = TenantRecords.count(context.tenant.id, LedgerMutationGroup)
    baseline_edges = TenantRecords.count(context.tenant.id, DocumentEdge)
    baseline_journals = TenantRecords.count(context.tenant.id, JournalEntry)

    assert {:error, {:processing_failed, detail}} =
             Webhook.process_verified(event, raw, timestamp,
               payment_link_application_fault: :before_terminal
             )

    assert inspect(detail) =~ "payment_link_application_fault"
    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == baseline_versions
    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == baseline_mutations
    assert TenantRecords.count(context.tenant.id, LedgerMutationGroup) == baseline_groups
    assert TenantRecords.count(context.tenant.id, DocumentEdge) == baseline_edges
    assert TenantRecords.count(context.tenant.id, JournalEntry) == baseline_journals
    assert TenantRecords.get!(context.tenant.id, Payment, payment.id).invoice_id == nil
    assert TenantRecords.get!(context.tenant.id, Invoice, invoice.id).payment_status == :unpaid

    rolled_back_sidecar = TenantRecords.get!(context.tenant.id, CheckoutSession, sidecar.id)
    assert rolled_back_sidecar.status == "active"
    assert is_nil(rolled_back_sidecar.delivery_event_id)
    assert is_nil(rolled_back_sidecar.payment_id)
    assert is_nil(rolled_back_sidecar.payment_root_digest)

    assert PaymentLinks.get_payment_link(context.tenant.id, invoice.id)
           |> elem(1)
           |> Map.fetch!(:status) == "active"

    assert {:ok, %{replay?: false}} = Webhook.process_verified(event, raw, timestamp)
    assert TenantRecords.get!(context.tenant.id, Payment, payment.id).invoice_id == invoice.id
  end

  test "Payment root mismatches roll back the delivery claim and every effect", context do
    invoice = invoice!(context, "payment-link-root-authority")
    other_invoice = invoice!(context, "payment-link-root-other")
    payment_intent = "pi_#{Ecto.UUID.generate()}"
    payment = payment!(context, payment_intent)
    sidecar = checkout!(context, invoice, "cs_root_authority", payment_intent)
    event = completed_event(context, sidecar, payment_intent, "evt_root_authority")
    raw = Jason.encode!(event)
    timestamp = System.system_time(:second)

    baseline = effect_counts(context.tenant.id)

    mutations = [
      allocation_to_other_invoice: fn payload ->
        put_in(payload, ["allocations", Access.at(0), "invoice_id"], other_invoice.id)
      end,
      altered_amount: &Map.put(&1, "amount", "101"),
      altered_currency: &Map.put(&1, "currency", "EUR"),
      extra_allocation: fn payload ->
        update_in(payload, ["allocations"], fn [allocation] ->
          [allocation, Map.put(allocation, "allocation_id", "unauthorized-extra")]
        end)
      end,
      substituted_payment: &Map.put(&1, "source_id", "pi_substituted")
    ]

    Enum.each(mutations, fn {case_name, mutate} ->
      assert {:error, reason} =
               Webhook.process_verified(event, raw, timestamp,
                 payment_link_payment_payload_test_fun: mutate
               )

      assert inspect(reason) =~ "payment_link_payment_root_mismatch" or
               reason == :resource_update_locator_missing,
             "#{case_name} unexpectedly returned #{inspect(reason)}"

      assert effect_counts(context.tenant.id) == baseline
      assert TenantRecords.get!(context.tenant.id, Payment, payment.id).invoice_id == nil
      assert TenantRecords.get!(context.tenant.id, Invoice, invoice.id).payment_status == :unpaid

      assert TenantRecords.get!(context.tenant.id, Invoice, other_invoice.id).payment_status ==
               :unpaid

      rolled_back_sidecar = TenantRecords.get!(context.tenant.id, CheckoutSession, sidecar.id)
      assert rolled_back_sidecar.status == "active"
      assert is_nil(rolled_back_sidecar.delivery_event_id)
      assert is_nil(rolled_back_sidecar.payment_id)
      assert is_nil(rolled_back_sidecar.payment_root_digest)
    end)

    assert {:ok, %{replay?: false}} = Webhook.process_verified(event, raw, timestamp)
    assert TenantRecords.get!(context.tenant.id, Payment, payment.id).invoice_id == invoice.id
  end

  test "checkout retries reuse one immutable active provider session", context do
    invoice = invoice!(context, "payment-link-checkout-reuse")
    put_link!(context, invoice, "reuse")
    parent = self()

    create = fn ->
      send(parent, :provider_checkout_created)
      session_id = "cs_#{Ecto.UUID.generate()}"

      {:ok,
       %{
         "id" => session_id,
         "object" => "checkout.session",
         "url" => "https://example.test/pay/#{session_id}",
         "metadata" => %{
           "backfill_invoice_id" => invoice.id,
           "backfill_tenant_id" => context.tenant.id
         }
       }}
    end

    assert {:error, :invalid_token} =
             CheckoutAuthority.create_or_reuse_checkout_session(invoice, "replaced-token", create)

    refute_receive :provider_checkout_created

    assert {:ok, first} =
             CheckoutAuthority.create_or_reuse_checkout_session(invoice, "token-reuse", create)

    assert {:ok, second} =
             CheckoutAuthority.create_or_reuse_checkout_session(invoice, "token-reuse", create)

    assert Map.take(first, ["id", "object", "payment_link", "url"]) == second
    assert_receive :provider_checkout_created
    refute_receive :provider_checkout_created

    put_link!(context, invoice, "replacement")

    assert {:error, :invalid_token} =
             CheckoutAuthority.create_or_reuse_checkout_session(invoice, "token-reuse", create)

    refute_receive :provider_checkout_created

    assert {:ok, replacement} =
             CheckoutAuthority.create_or_reuse_checkout_session(
               invoice,
               "token-replacement",
               create
             )

    assert replacement["id"] != second["id"]
    assert_receive :provider_checkout_created

    assert CheckoutSession
           |> where([row], row.tenant_id == ^context.tenant.id and row.invoice_id == ^invoice.id)
           |> then(&TenantRecords.count(context.tenant.id, &1)) == 2
  end

  test "either authorized checkout session may settle first and the later one closes safely",
       context do
    Enum.each([:first_then_second, :second_then_first], fn order ->
      invoice = invoice!(context, "payment-link-two-sessions-#{order}")
      first_intent = "pi_#{Ecto.UUID.generate()}"
      second_intent = "pi_#{Ecto.UUID.generate()}"
      first_payment = payment!(context, first_intent)
      second_payment = payment!(context, second_intent)
      first_sidecar = checkout!(context, invoice, "cs_#{order}_first", first_intent)

      second_sidecar =
        checkout_on_existing_link!(context, invoice, "cs_#{order}_second", second_intent)

      deliveries = [
        {first_sidecar, first_intent, first_payment, "evt_#{order}_first"},
        {second_sidecar, second_intent, second_payment, "evt_#{order}_second"}
      ]

      deliveries = if order == :second_then_first, do: Enum.reverse(deliveries), else: deliveries

      [
        {winning_sidecar, winning_intent, winning_payment, winning_event},
        {losing_sidecar, losing_intent, losing_payment, losing_event}
      ] = deliveries

      completed = completed_event(context, winning_sidecar, winning_intent, winning_event)

      assert {:ok, %{replay?: false}} =
               Webhook.process_verified(
                 completed,
                 Jason.encode!(completed),
                 System.system_time(:second)
               )

      baseline = effect_counts(context.tenant.id)
      late = completed_event(context, losing_sidecar, losing_intent, losing_event)

      assert {:ok, %{replay?: false, effect: %{"outcome" => "superseded"}}} =
               Webhook.process_verified(late, Jason.encode!(late), System.system_time(:second))

      assert effect_counts(context.tenant.id) == baseline

      assert TenantRecords.get!(context.tenant.id, Payment, winning_payment.id).invoice_id ==
               invoice.id

      assert TenantRecords.get!(context.tenant.id, Payment, losing_payment.id).invoice_id == nil

      assert TenantRecords.get!(context.tenant.id, CheckoutSession, winning_sidecar.id).status ==
               "paid"

      assert TenantRecords.get!(context.tenant.id, CheckoutSession, losing_sidecar.id).status ==
               "superseded"

      assert {:ok, %{replay?: true, effect: %{"outcome" => "superseded"}}} =
               Webhook.process_verified(late, Jason.encode!(late), System.system_time(:second))

      assert effect_counts(context.tenant.id) == baseline
    end)
  end

  @tag :payment_link_concurrency
  test "simultaneous distinct sessions serialize one settlement and safely close the other",
       context do
    invoice = invoice!(context, "payment-link-two-session-race")
    first_intent = "pi_#{Ecto.UUID.generate()}"
    second_intent = "pi_#{Ecto.UUID.generate()}"
    first_payment = payment!(context, first_intent)
    second_payment = payment!(context, second_intent)
    first_sidecar = checkout!(context, invoice, "cs_race_first", first_intent)
    second_sidecar = checkout_on_existing_link!(context, invoice, "cs_race_second", second_intent)
    timestamp = System.system_time(:second)

    deliveries = [
      {first_sidecar, completed_event(context, first_sidecar, first_intent, "evt_race_first")},
      {second_sidecar, completed_event(context, second_sidecar, second_intent, "evt_race_second")}
    ]

    parent = self()

    tasks =
      Enum.map(deliveries, fn {_sidecar, event} ->
        Task.async(fn ->
          send(parent, {:distinct_session_ready, self()})

          receive do
            :process_distinct_session ->
              Webhook.process_verified(event, Jason.encode!(event), timestamp)
          end
        end)
      end)

    Enum.each(tasks, fn task ->
      task_pid = task.pid
      assert_receive {:distinct_session_ready, ^task_pid}
    end)

    Enum.each(tasks, &send(&1.pid, :process_distinct_session))
    results = Enum.map(tasks, &Task.await(&1, 30_000))

    assert Enum.count(results, fn
             {:ok, %{effect: %{"outcome" => "superseded"}}} -> false
             {:ok, %{replay?: false}} -> true
             _result -> false
           end) == 1

    Enum.zip(deliveries, results)
    |> Enum.each(fn
      {_delivery, {:ok, _result}} ->
        :ok

      {{_sidecar, event}, {:error, {:retryable, _reason}}} ->
        assert {:ok, %{effect: %{"outcome" => "superseded"}}} =
                 Webhook.process_verified(event, Jason.encode!(event), timestamp)
    end)

    statuses =
      [first_sidecar, second_sidecar]
      |> Enum.map(&TenantRecords.get!(context.tenant.id, CheckoutSession, &1.id).status)
      |> Enum.sort()

    assert statuses == ["paid", "superseded"]

    payment_invoice_ids =
      [first_payment, second_payment]
      |> Enum.map(&TenantRecords.get!(context.tenant.id, Payment, &1.id).invoice_id)

    assert Enum.count(payment_invoice_ids, &(&1 == invoice.id)) == 1

    assert DocumentEdge
           |> where(
             [edge],
             edge.tenant_id == ^context.tenant.id and edge.target_document_id == ^invoice.id
           )
           |> then(&TenantRecords.count(context.tenant.id, &1)) == 1
  end

  test "delivery processing release is persisted separately from checkout release", context do
    previous = System.get_env("BACKFILL_RELEASE_DIGEST")
    on_exit(fn -> restore_env("BACKFILL_RELEASE_DIGEST", previous) end)
    System.put_env("BACKFILL_RELEASE_DIGEST", "checkout-release")

    invoice = invoice!(context, "payment-link-release")
    payment_intent = "pi_#{Ecto.UUID.generate()}"
    _payment = payment!(context, payment_intent)
    sidecar = checkout!(context, invoice, "cs_release", payment_intent)
    assert sidecar.executor_version == "checkout-release"

    System.put_env("BACKFILL_RELEASE_DIGEST", "processing-release")
    event = completed_event(context, sidecar, payment_intent, "evt_release")

    assert {:ok, %{replay?: false}} =
             Webhook.process_verified(event, Jason.encode!(event), System.system_time(:second))

    processed = TenantRecords.get!(context.tenant.id, CheckoutSession, sidecar.id)
    assert processed.executor_version == "checkout-release"
    assert processed.delivery_executor_version == "processing-release"

    assert processed.delivery_executor_digest ==
             CheckoutAuthority.delivery_executor_digest(processed)
  end

  test "expired delivery is sidecar-only and wrong-tenant or stale heads cannot mutate",
       context do
    invoice = invoice!(context, "payment-link-expired")
    sidecar = checkout!(context, invoice, "cs_expired", nil)
    event = expired_event(context, sidecar, "evt_expired")
    raw = Jason.encode!(event)
    timestamp = System.system_time(:second)
    baseline_versions = TenantRecords.count(context.tenant.id, CanonicalVersion)
    baseline_mutations = TenantRecords.count(context.tenant.id, CanonicalMutation)

    assert {:error, :payment_link_signature_timestamp_invalid} =
             Webhook.process_verified(event, raw, timestamp - 301)

    assert {:ok, %{effect: %{"outcome" => "sidecar_only"}}} =
             Webhook.process_verified(event, raw, timestamp)

    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == baseline_versions
    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == baseline_mutations

    assert {:ok, %{status: "expired"}} =
             PaymentLinks.get_payment_link(context.tenant.id, invoice.id)

    wrong_tenant =
      put_in(event, ["data", "object", "metadata", "backfill_tenant_id"], Ecto.UUID.generate())

    assert {:error, :payment_link_checkout_authority_missing} =
             Webhook.process_verified(wrong_tenant, Jason.encode!(wrong_tenant), timestamp)

    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == baseline_mutations
  end

  test "stale Invoice head and reordered terminal deliveries fail before accounting effects",
       context do
    invoice = invoice!(context, "payment-link-stale")
    payment_intent = "pi_#{Ecto.UUID.generate()}"
    payment = payment!(context, payment_intent)
    sidecar = checkout!(context, invoice, "cs_stale", payment_intent)

    assert {:ok, %{version: invoice_head}} =
             StoredIntegrity.current_head(context.tenant.id, invoice.id, [
               "finance.invoice",
               "invoice"
             ])

    assert {:ok, _new_head} =
             Versioning.create_version(invoice, "finance.invoice", context.tenant.id,
               payload_map: Map.put(invoice_head.payload, "memo", "head changed")
             )

    completion = completed_event(context, sidecar, payment_intent, "evt_stale")
    baseline_versions = TenantRecords.count(context.tenant.id, CanonicalVersion)
    baseline_mutations = TenantRecords.count(context.tenant.id, CanonicalMutation)

    assert {:error, :payment_link_invoice_head_changed} =
             Webhook.process_verified(
               completion,
               Jason.encode!(completion),
               System.system_time(:second)
             )

    assert TenantRecords.get!(context.tenant.id, Payment, payment.id).invoice_id == nil
    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == baseline_versions
    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == baseline_mutations

    ordered_invoice = invoice!(context, "payment-link-reordered")
    ordered_sidecar = checkout!(context, ordered_invoice, "cs_reordered", nil)
    expiry = expired_event(context, ordered_sidecar, "evt_expiry_first")
    now = System.system_time(:second)

    assert {:ok, %{effect: %{"outcome" => "sidecar_only"}}} =
             Webhook.process_verified(expiry, Jason.encode!(expiry), now)

    late_completion =
      completed_event(context, ordered_sidecar, payment_intent, "evt_completion_late")

    assert {:error, :payment_link_delivery_replay_mismatch} =
             Webhook.process_verified(late_completion, Jason.encode!(late_completion), now)

    assert TenantRecords.get!(context.tenant.id, Payment, payment.id).invoice_id == nil

    assert TenantRecords.get!(context.tenant.id, Invoice, ordered_invoice.id).payment_status ==
             :unpaid
  end

  @tag :payment_link_concurrency
  test "concurrent exact deliveries serialize to one original effect", context do
    invoice = invoice!(context, "payment-link-concurrent")
    payment_intent = "pi_#{Ecto.UUID.generate()}"
    payment = payment!(context, payment_intent)
    sidecar = checkout!(context, invoice, "cs_concurrent", payment_intent)
    event = completed_event(context, sidecar, payment_intent, "evt_concurrent")
    raw = Jason.encode!(event)
    timestamp = System.system_time(:second)
    parent = self()

    tasks =
      Enum.map(1..2, fn _index ->
        Task.async(fn ->
          send(parent, {:payment_link_delivery_ready, self()})

          receive do
            :process_payment_link_delivery ->
              Webhook.process_verified(event, raw, timestamp)
          end
        end)
      end)

    Enum.each(tasks, fn task ->
      task_pid = task.pid
      assert_receive {:payment_link_delivery_ready, ^task_pid}
    end)

    Enum.each(tasks, &send(&1.pid, :process_payment_link_delivery))

    results = Enum.map(tasks, &Task.await(&1, 30_000))

    assert Enum.count(results, &match?({:ok, %{replay?: false}}, &1)) == 1

    assert Enum.any?(results, fn
             {:ok, %{replay?: true}} -> true
             {:error, {:retryable, :payment_link_delivery_processing}} -> true
             _result -> false
           end)

    [{:ok, %{effect: original}}] =
      Enum.filter(results, &match?({:ok, %{replay?: false}}, &1))

    assert {:ok, %{replay?: true, effect: ^original}} =
             Webhook.process_verified(event, raw, timestamp)

    assert TenantRecords.get!(context.tenant.id, Payment, payment.id).invoice_id == invoice.id

    assert DocumentEdge
           |> where(
             [edge],
             edge.tenant_id == ^context.tenant.id and edge.source_document_id == ^payment.id and
               edge.target_document_id == ^invoice.id
           )
           |> then(&TenantRecords.count(context.tenant.id, &1)) == 1
  end

  defp checkout!(context, invoice, checkout_id, payment_intent) do
    put_link!(context, invoice, checkout_id)
    checkout_on_existing_link!(context, invoice, checkout_id, payment_intent)
  end

  defp put_link!(context, invoice, checkout_id) do
    {:ok, schema} =
      Schema.new(%{
        token: "token-#{checkout_id}",
        url: "https://example.test/pay/#{checkout_id}",
        status: "active",
        created_at: DateTime.utc_now()
      })

    {:ok, _link} = PaymentLinks.put_payment_link(context.tenant.id, invoice.id, schema)
  end

  defp checkout_on_existing_link!(context, invoice, checkout_id, payment_intent) do
    session = %{
      "id" => checkout_id,
      "object" => "checkout.session",
      "url" => "https://example.test/pay/#{checkout_id}",
      "payment_intent" => payment_intent,
      "metadata" => %{
        "backfill_invoice_id" => invoice.id,
        "backfill_tenant_id" => context.tenant.id
      }
    }

    assert {:ok, %CheckoutSession{} = sidecar} =
             CheckoutAuthority.record_checkout_session(invoice, session)

    sidecar
  end

  defp completed_event(context, sidecar, payment_intent, event_id) do
    %{
      "api_version" => "2026-07-01",
      "id" => "#{event_id}_#{context.tenant.id}",
      "object" => "event",
      "type" => "checkout.session.completed",
      "data" => %{
        "object" => %{
          "amount_total" => 10_000,
          "currency" => "usd",
          "id" => sidecar.checkout_session_id,
          "metadata" => %{
            "backfill_invoice_id" => sidecar.invoice_id,
            "backfill_tenant_id" => context.tenant.id
          },
          "object" => "checkout.session",
          "payment_intent" => payment_intent
        }
      }
    }
  end

  defp expired_event(context, sidecar, event_id) do
    completed_event(context, sidecar, nil, event_id)
    |> Map.put("type", "checkout.session.expired")
    |> update_in(["data", "object"], &Map.drop(&1, ["amount_total"]))
  end

  defp payment!(context, payment_intent) do
    payload = %{
      "amount" => "100",
      "currency" => "USD",
      "status" => "completed",
      "customer_id" => context.customer.id,
      "deposit_to_account_id" => context.account.id,
      "occurred_at" => "2026-07-26T08:09:10Z",
      "payment_id" => payment_intent,
      "source_id" => payment_intent,
      "source_system" => "stripe",
      "allocations" => [],
      "metadata" => %{"payment_intent" => payment_intent}
    }

    key = "payment-link-payment-#{payment_intent}"

    mutation_context =
      MutationContext.for_system(context.tenant.id,
        executor_id: "payment-link-test",
        executor_version: "test-v1",
        executor_digest: String.duplicate("d", 64),
        idempotency_scope: "payment-link-test:create",
        idempotency_key: key,
        accepted_at: ~U[2026-07-26 08:09:10.000000Z]
      )

    assert {:ok, event} =
             ResourcePropagation.event_context(:payment, mutation_context, payload, key)

    assert {:ok, result} =
             PaymentWorkflow.process(context.tenant, payload,
               command_action: :create,
               mutation_context: mutation_context,
               mutation_event: event,
               quarantine?: false
             )

    TenantRecords.get!(context.tenant.id, Payment, result.document_id)
  end

  defp customer!(tenant) do
    {:ok, customer} =
      Finance.create_canonical_customer(
        %{
          tenant_id: tenant.id,
          canonical: %{
            "currency" => "USD",
            "name" => "Payment link customer",
            "source_id" => "customer-#{Ecto.UUID.generate()}",
            "source_system" => "test"
          }
        },
        tenant: tenant.id,
        authorize?: false
      )

    customer
  end

  defp invoice!(context, source_id) do
    invoice =
      Invoice
      |> Ash.Changeset.for_create(:create, %{
        tenant_id: context.tenant.id,
        source_system: "test",
        source_id: "#{source_id}-#{Ecto.UUID.generate()}",
        document_type: "finance.invoice",
        document_number: source_id,
        customer_id: context.customer.id,
        approval_status: :approved,
        payment_status: :unpaid,
        currency: "USD",
        total_amount: Decimal.new("100"),
        balance_due: Decimal.new("100"),
        amount_paid: Decimal.new("0"),
        document_date: ~D[2026-07-26],
        effective_date: ~D[2026-07-26],
        recorded_at: ~U[2026-07-26 08:09:10Z]
      })
      |> Ash.create!(tenant: context.tenant.id, authorize?: false)

    {:ok, _version} =
      Versioning.create_version(invoice, "finance.invoice", context.tenant.id,
        payload_map: %{
          "amount_paid" => "0",
          "approval_status" => "approved",
          "balance_due" => "100",
          "currency" => "USD",
          "customer_id" => invoice.customer_id,
          "document_date" => "2026-07-26",
          "document_number" => invoice.document_number,
          "effective_date" => "2026-07-26",
          "issued_at" => "2026-07-26T08:09:10Z",
          "lines" => [%{"amount" => "100", "description" => "Invoice", "line_key" => "line-1"}],
          "payment_status" => "unpaid",
          "source_id" => invoice.source_id,
          "source_system" => invoice.source_system,
          "status" => "approved",
          "total_amount" => "100"
        }
      )

    invoice
  end

  defp account_by_slot!(tenant_id, slot) do
    Account
    |> Ash.Query.for_read(:read, %{}, tenant: tenant_id)
    |> Ash.Query.filter(slot == ^slot)
    |> Ash.read_one!(tenant: tenant_id, authorize?: false)
  end

  defp effect_counts(tenant_id) do
    %{
      edges: TenantRecords.count(tenant_id, DocumentEdge),
      groups: TenantRecords.count(tenant_id, LedgerMutationGroup),
      journals: TenantRecords.count(tenant_id, JournalEntry),
      mutations: TenantRecords.count(tenant_id, CanonicalMutation),
      versions: TenantRecords.count(tenant_id, CanonicalVersion)
    }
  end

  defp restore_env(key, nil), do: System.delete_env(key)
  defp restore_env(key, value), do: System.put_env(key, value)

  defp cleanup_fixture(tenant_id, user_id) do
    Repo.with_tenant(tenant_id, fn ->
      Repo.delete_all(
        from(job in Oban.Job,
          where: fragment("?->>'tenant_id' = ?", job.args, ^tenant_id)
        )
      )

      assert %{num_rows: 1} =
               Repo.query!("DELETE FROM tenants WHERE id = $1", [Ecto.UUID.dump!(tenant_id)])
    end)

    # Users are instance-wide and survive tenant deletion. Leaving this committed
    # fixture behind makes first-owner setup correctly reject an occupied instance.
    assert {1, nil} = Repo.delete_all(from(user in User, where: user.id == ^user_id))

    :ok
  end
end
