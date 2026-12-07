# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.ExpensePropagationTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  require Ash.Query

  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Domains.Ledger
  alias Backfill.Inbound.Finance.ExpenseWorkflow
  alias Backfill.Repo

  alias Backfill.Resources.{CanonicalMutation, CanonicalVersion, LedgerMutationGroup}
  alias Backfill.Resources.Finance.Expense

  setup do
    {user, tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture()

    %{actor: Actor.new(user, tenant, tenant_user), tenant: tenant, user: user}
  end

  test "authenticated create is attributed, reciprocal, retry-stable, and audited", context do
    provenance = provenance(:ui, :create, "ui-create-1")

    assert {:ok, first} =
             ExpenseWorkflow.process(context.tenant, payload("125.50"),
               actor: context.actor,
               actor_provenance: provenance
             )

    group = tenant_get!(context.tenant.id, LedgerMutationGroup, first.mutation_group_id)
    mutation = tenant_get!(context.tenant.id, CanonicalMutation, first.mutation_id)
    version = tenant_get!(context.tenant.id, CanonicalVersion, first.document_version_id)
    expense = tenant_get!(context.tenant.id, Expense, first.document_id)

    assert group.group_kind == :ui
    assert group.initiator_kind == :user
    assert group.initiator_id == context.user.id
    assert group.actor_id == context.user.id
    assert group.executor_id == "test-expense-ui-create"
    assert group.status == :committed
    assert mutation.mutation_group_id == group.id
    assert mutation.result_version_id == version.id
    assert mutation.document_id == expense.id
    assert mutation.expected_base_version_id == nil
    assert version.mutation_id == mutation.id
    assert version.provenance_coverage_state == :covered
    assert expense.source_id == version.payload["source_id"]
    assert String.starts_with?(expense.source_id, "ui-")

    assert Enum.any?(all_enqueued(worker: Backfill.Workers.AuditLogWorker), fn job ->
             job.args["resource_id"] == expense.id and job.args["actor_id"] == context.user.id
           end)

    assert {:ok, retry} =
             ExpenseWorkflow.process(context.tenant, payload("125.50"),
               actor: context.actor,
               actor_provenance: provenance
             )

    assert retry.document_id == first.document_id
    assert retry.document_version_id == first.document_version_id
    assert retry.mutation_id == first.mutation_id
    assert tenant_count(context.tenant.id, LedgerMutationGroup) == 1
    assert tenant_count(context.tenant.id, CanonicalMutation) == 1
    assert tenant_count(context.tenant.id, CanonicalVersion) == 1
  end

  test "authenticated update binds the exact base and preserves version lineage", context do
    assert {:ok, created} =
             ExpenseWorkflow.process(context.tenant, payload("100.00"),
               actor: context.actor,
               actor_provenance: provenance(:api, :create, "api-create-1")
             )

    expense = tenant_get!(context.tenant.id, Expense, created.document_id)

    update_payload =
      "175.00"
      |> payload()
      |> Map.put("expense_id", expense.source_id)
      |> Map.put("source_id", expense.source_id)
      |> Map.put("connection_id", expense.connection_id)
      |> Map.put("description", "Updated expense")

    assert {:ok, updated} =
             ExpenseWorkflow.process(context.tenant, update_payload,
               actor: context.actor,
               actor_provenance:
                 provenance(:api, :update, "api-update-1", target_document_id: expense.id)
             )

    mutation = tenant_get!(context.tenant.id, CanonicalMutation, updated.mutation_id)
    version = tenant_get!(context.tenant.id, CanonicalVersion, updated.document_version_id)

    assert updated.document_id == created.document_id
    assert mutation.expected_base_version_id == created.document_version_id
    assert mutation.result_version_id == version.id
    assert version.parent_version_id == created.document_version_id
    assert version.mutation_id == mutation.id

    assert Decimal.eq?(
             tenant_get!(context.tenant.id, Expense, created.document_id).amount,
             Decimal.new("175.00")
           )
  end

  test "authenticated update fails before mutation when locator names another document",
       context do
    assert {:ok, first} =
             ExpenseWorkflow.process(context.tenant, payload("40.00"),
               actor: context.actor,
               actor_provenance: provenance(:api, :create, "api-create-target-1")
             )

    assert {:ok, second} =
             ExpenseWorkflow.process(context.tenant, payload("60.00"),
               actor: context.actor,
               actor_provenance: provenance(:api, :create, "api-create-target-2")
             )

    first_expense = tenant_get!(context.tenant.id, Expense, first.document_id)

    update_payload =
      "75.00"
      |> payload()
      |> Map.put("expense_id", first_expense.source_id)
      |> Map.put("source_id", first_expense.source_id)
      |> Map.put("connection_id", first_expense.connection_id)

    assert {:error, :expense_update_target_mismatch} =
             ExpenseWorkflow.process(context.tenant, update_payload,
               actor: context.actor,
               actor_provenance:
                 provenance(:api, :update, "api-update-wrong-target",
                   target_document_id: second.document_id
                 )
             )

    assert tenant_count(context.tenant.id, Expense) == 2
    assert tenant_count(context.tenant.id, LedgerMutationGroup) == 2
    assert tenant_count(context.tenant.id, CanonicalMutation) == 2
    assert tenant_count(context.tenant.id, CanonicalVersion) == 2

    assert Decimal.eq?(
             tenant_get!(context.tenant.id, Expense, first.document_id).amount,
             Decimal.new("40.00")
           )

    assert Decimal.eq?(
             tenant_get!(context.tenant.id, Expense, second.document_id).amount,
             Decimal.new("60.00")
           )
  end

  test "changed intent under one authenticated command key fails closed", context do
    provenance = provenance(:mcp, :create, "mcp-create-1")

    assert {:ok, first} =
             ExpenseWorkflow.process(context.tenant, payload("80.00"),
               actor: context.actor,
               actor_provenance: provenance
             )

    assert {:error, {:processing_failed, detail}} =
             ExpenseWorkflow.process(context.tenant, payload("90.00"),
               actor: context.actor,
               actor_provenance: provenance
             )

    assert inspect(detail) =~ "event_idempotency_conflict"
    assert tenant_count(context.tenant.id, LedgerMutationGroup) == 1
    assert tenant_count(context.tenant.id, CanonicalMutation) == 1
    assert tenant_count(context.tenant.id, CanonicalVersion) == 1

    assert Decimal.eq?(
             tenant_get!(context.tenant.id, Expense, first.document_id).amount,
             Decimal.new("80.00")
           )
  end

  test "missing trusted actor or request identity cannot mutate Expense state", context do
    assert {:error, :provenance_actor_required} =
             ExpenseWorkflow.process(context.tenant, payload("10.00"),
               actor_provenance: provenance(:ui, :create, "missing-actor")
             )

    assert {:error, :expense_actor_provenance_required} =
             ExpenseWorkflow.process(context.tenant, payload("10.00"),
               actor: context.actor,
               actor_provenance: [surface: :ui, action: :create]
             )

    assert {:error, :expense_update_target_required} =
             ExpenseWorkflow.process(context.tenant, payload("10.00"),
               actor: context.actor,
               actor_provenance: provenance(:ui, :update, "missing-update-target")
             )

    assert tenant_count(context.tenant.id, Expense) == 0
    assert tenant_count(context.tenant.id, LedgerMutationGroup) == 0
    assert tenant_count(context.tenant.id, CanonicalMutation) == 0
    assert tenant_count(context.tenant.id, CanonicalVersion) == 0
  end

  test "semantic lifecycle actions are reciprocal, retry-stable, and one-to-one", context do
    expense = create_expense!(context, "lifecycle", true)
    submit_provenance = provenance(:ui, :submit, "ui-submit-1")

    assert {:ok, submitted} =
             ExpenseWorkflow.perform_action(context.tenant, expense, :submit, %{},
               actor: context.actor,
               actor_provenance: submit_provenance
             )

    assert submitted.approval_status == :pending_approval
    assert_semantic_mutation!(context.tenant.id, submitted.id, "submit", :patch)

    assert {:ok, retried} =
             ExpenseWorkflow.perform_action(context.tenant, expense, :submit, %{},
               actor: context.actor,
               actor_provenance: submit_provenance
             )

    assert retried.id == submitted.id
    assert tenant_count(context.tenant.id, CanonicalMutation) == 2
    assert tenant_count(context.tenant.id, CanonicalVersion) == 2

    assert {:ok, approved} =
             ExpenseWorkflow.perform_action(context.tenant, submitted, :approve, %{},
               actor: context.actor,
               actor_provenance: provenance(:ui, :approve, "ui-approve-1")
             )

    assert approved.approval_status == :approved
    assert approved.approved_at
    assert approved.approved_by == context.user.email
    assert_semantic_mutation!(context.tenant.id, approved.id, "approve", :patch)
    assert tenant_count(context.tenant.id, CanonicalMutation) == 3
    assert tenant_count(context.tenant.id, CanonicalVersion) == 3
  end

  test "post orders submit then approve deterministically without legacy side effects", context do
    expense = create_expense!(context, "post", true)
    post_provenance = provenance(:ui, :post, "ui-post-1")

    assert {:ok, approved} =
             ExpenseWorkflow.post(context.tenant, expense,
               actor: context.actor,
               actor_provenance: post_provenance
             )

    assert approved.approval_status == :approved

    mutations =
      CanonicalMutation
      |> Ash.Query.filter(document_id == ^expense.id)
      |> Ash.Query.sort(document_sequence: :asc)
      |> Ash.read!(tenant: context.tenant.id, authorize?: false)

    assert Enum.map(mutations, & &1.command["semantic_action"]) == [nil, "submit", "approve"]
    assert Enum.map(mutations, & &1.group_ordinal) == [1, 1, 2]
    assert tenant_count(context.tenant.id, CanonicalVersion) == 3

    assert Enum.all?(mutations, fn mutation ->
             mutation.result_version_id &&
               tenant_get!(context.tenant.id, CanonicalVersion, mutation.result_version_id).mutation_id ==
                 mutation.id
           end)

    assert {:ok, retry} =
             ExpenseWorkflow.post(context.tenant, expense,
               actor: context.actor,
               actor_provenance: post_provenance
             )

    assert retry.id == approved.id
    assert tenant_count(context.tenant.id, CanonicalMutation) == 3
    assert tenant_count(context.tenant.id, CanonicalVersion) == 3
  end

  test "categorize and void use semantic atomic operations", context do
    expense = create_expense!(context, "categorize")

    account =
      Ledger.create_canonical_account!(
        %{
          tenant_id: context.tenant.id,
          source_system: "test",
          source_id: "expense-account-#{System.unique_integer([:positive])}",
          name: "Travel",
          type: "expense",
          sub_type: "travel",
          active: true
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    assert {:ok, categorized} =
             ExpenseWorkflow.perform_action(
               context.tenant,
               expense,
               :categorize,
               %{expense_account_id: account.id},
               actor: context.actor,
               actor_provenance: provenance(:ui, :categorize, "ui-categorize-1")
             )

    assert categorized.expense_account_id == account.id
    assert_semantic_mutation!(context.tenant.id, categorized.id, "categorize", :correct)

    assert {:ok, voided} =
             ExpenseWorkflow.perform_action(context.tenant, categorized, :void, %{},
               actor: context.actor,
               actor_provenance: provenance(:ui, :void, "ui-void-1")
             )

    assert voided.approval_status == :void
    assert_semantic_mutation!(context.tenant.id, voided.id, "void", :void)
    assert tenant_count(context.tenant.id, CanonicalMutation) == 3
    assert tenant_count(context.tenant.id, CanonicalVersion) == 3

    assert [void_version] =
             CanonicalVersion
             |> Ash.Query.filter(document_id == ^voided.id and version_type == :tombstone)
             |> Ash.read!(tenant: context.tenant.id, authorize?: false)

    assert tenant_get!(context.tenant.id, CanonicalMutation, void_version.mutation_id).operation ==
             :void
  end

  test "semantic delete tombstones a draft without hard delete and retries one-to-one", context do
    expense = create_expense!(context, "delete")
    delete_provenance = provenance(:api, :delete, "api-delete-1")

    assert {:ok, deleted} =
             ExpenseWorkflow.perform_action(context.tenant, expense, :delete, %{},
               actor: context.actor,
               actor_provenance: delete_provenance
             )

    assert deleted.approval_status == :void

    assert %Expense{id: id, approval_status: :void} =
             tenant_get!(context.tenant.id, Expense, expense.id)

    assert id == expense.id

    mutation =
      CanonicalMutation
      |> Ash.Query.filter(document_id == ^expense.id and operation == :tombstone)
      |> Ash.read_one!(tenant: context.tenant.id, authorize?: false)

    version = tenant_get!(context.tenant.id, CanonicalVersion, mutation.result_version_id)
    group = tenant_get!(context.tenant.id, LedgerMutationGroup, mutation.mutation_group_id)

    assert mutation.command_codec_version == 6
    assert mutation.command["operation"] == "tombstone"
    assert mutation.command["semantic_action"] == "delete"
    assert mutation.command["hook_execution"] == mutation.read_set["hook_execution"]

    assert mutation.command["hook_execution"]["selection"]["execution_surface"] ==
             "not_hook_capable"

    assert mutation.outcome == :version_created
    assert version.version_type == :tombstone
    assert version.mutation_id == mutation.id
    assert group.group_kind == :api
    assert group.executor_id == "test-expense-api-delete"
    assert group.actor_id == context.user.id
    assert group.status == :committed

    mutation_count = tenant_count(context.tenant.id, CanonicalMutation)
    version_count = tenant_count(context.tenant.id, CanonicalVersion)

    assert {:ok, retry} =
             ExpenseWorkflow.perform_action(context.tenant, expense, :delete, %{},
               actor: context.actor,
               actor_provenance: delete_provenance
             )

    assert retry.id == expense.id
    assert retry.approval_status == :void
    assert tenant_count(context.tenant.id, CanonicalMutation) == mutation_count
    assert tenant_count(context.tenant.id, CanonicalVersion) == version_count

    assert {:error, :expense_action_state_invalid} =
             ExpenseWorkflow.perform_action(context.tenant, retry, :delete, %{},
               actor: context.actor,
               actor_provenance: provenance(:api, :delete, "api-delete-distinct")
             )

    assert tenant_count(context.tenant.id, CanonicalMutation) == mutation_count
    assert tenant_count(context.tenant.id, CanonicalVersion) == version_count
  end

  test "semantic delete rolls back every side effect and rejects tenant mismatch", context do
    expense = create_expense!(context, "delete-rollback")
    mutation_count = tenant_count(context.tenant.id, CanonicalMutation)
    version_count = tenant_count(context.tenant.id, CanonicalVersion)
    group_count = tenant_count(context.tenant.id, LedgerMutationGroup)

    assert {:error, {:processing_failed, detail}} =
             ExpenseWorkflow.perform_action(context.tenant, expense, :delete, %{},
               actor: context.actor,
               actor_provenance: provenance(:api, :delete, "api-delete-rollback"),
               policy_enqueue_fun: fn _version, _tenant_id -> {:error, :injected_failure} end
             )

    assert inspect(detail) =~ "injected_failure"
    assert tenant_get!(context.tenant.id, Expense, expense.id).approval_status == :draft
    assert tenant_count(context.tenant.id, CanonicalMutation) == mutation_count
    assert tenant_count(context.tenant.id, CanonicalVersion) == version_count
    assert tenant_count(context.tenant.id, LedgerMutationGroup) == group_count

    {other_user, other_tenant, other_tenant_user} =
      AccountsFixtures.user_with_tenant_fixture()

    other_actor = Actor.new(other_user, other_tenant, other_tenant_user)

    assert {:error, :tenant_mismatch} =
             ExpenseWorkflow.perform_action(other_tenant, expense, :delete, %{},
               actor: other_actor,
               actor_provenance: provenance(:api, :delete, "api-delete-wrong-tenant")
             )

    assert tenant_get!(context.tenant.id, Expense, expense.id).approval_status == :draft
    assert tenant_count(context.tenant.id, CanonicalMutation) == mutation_count
    assert tenant_count(context.tenant.id, CanonicalVersion) == version_count
  end

  test "semantic failures do not leave canonical or policy half-writes", context do
    expense = create_expense!(context, "rollback")
    initial_mutations = tenant_count(context.tenant.id, CanonicalMutation)
    initial_versions = tenant_count(context.tenant.id, CanonicalVersion)

    assert {:error, {:processing_failed, detail}} =
             ExpenseWorkflow.perform_action(context.tenant, expense, :submit, %{},
               actor: context.actor,
               actor_provenance: provenance(:ui, :submit, "ui-submit-rollback"),
               policy_enqueue_fun: fn _version, _tenant_id -> {:error, :injected_failure} end
             )

    assert inspect(detail) =~ "injected_failure"
    assert tenant_get!(context.tenant.id, Expense, expense.id).approval_status == :draft
    assert tenant_count(context.tenant.id, CanonicalMutation) == initial_mutations
    assert tenant_count(context.tenant.id, CanonicalVersion) == initial_versions

    assert {:ok, submitted} =
             ExpenseWorkflow.perform_action(context.tenant, expense, :submit, %{},
               actor: context.actor,
               actor_provenance: provenance(:ui, :submit, "ui-submit-not-ready")
             )

    before_approve_mutations = tenant_count(context.tenant.id, CanonicalMutation)
    before_approve_versions = tenant_count(context.tenant.id, CanonicalVersion)

    assert {:error, {:processing_failed, readiness_error}} =
             ExpenseWorkflow.perform_action(context.tenant, submitted, :approve, %{},
               actor: context.actor,
               actor_provenance: provenance(:ui, :approve, "ui-approve-not-ready")
             )

    assert inspect(readiness_error) =~ "missing account"

    assert tenant_get!(context.tenant.id, Expense, expense.id).approval_status ==
             :pending_approval

    assert tenant_count(context.tenant.id, CanonicalMutation) == before_approve_mutations
    assert tenant_count(context.tenant.id, CanonicalVersion) == before_approve_versions

    assert {:error, :expense_action_identity_mismatch} =
             ExpenseWorkflow.perform_action(context.tenant, expense, :submit, %{},
               actor: context.actor,
               actor_provenance: provenance(:ui, :approve, "forged-action")
             )

    assert tenant_get!(context.tenant.id, Expense, expense.id).approval_status ==
             :pending_approval
  end

  defp provenance(surface, action, key, opts \\ []) do
    Keyword.merge(
      [
        surface: surface,
        action: action,
        idempotency_key: key,
        correlation_id: "correlation-#{key}",
        executor_id: "test-expense-#{surface}-#{action}",
        executor_version: "test-v1",
        executor_digest: String.duplicate("d", 64)
      ],
      opts
    )
  end

  defp payload(amount) do
    %{
      "amount" => amount,
      "currency" => "USD",
      "document_date" => "2026-07-21",
      "effective_date" => "2026-07-21",
      "expense_date" => "2026-07-21",
      "source_system" => "test-authenticated",
      "status" => "draft",
      "description" => "Authenticated expense"
    }
  end

  defp create_expense!(context, key, ready? \\ false) do
    payload =
      if ready? do
        expense_account = create_account!(context, key, "expense", "expense")
        payment_account = create_account!(context, key, "cash", "asset")

        payload("100.00")
        |> Map.put("expense_account_id", expense_account.id)
        |> Map.put("payment_account_id", payment_account.id)
      else
        payload("100.00")
      end

    assert {:ok, result} =
             ExpenseWorkflow.process(context.tenant, payload,
               actor: context.actor,
               actor_provenance: provenance(:ui, :create, "ui-create-#{key}")
             )

    tenant_get!(context.tenant.id, Expense, result.document_id)
  end

  defp create_account!(context, key, suffix, type) do
    Ledger.create_canonical_account!(
      %{
        tenant_id: context.tenant.id,
        source_system: "test",
        source_id: "#{key}-#{suffix}-#{System.unique_integer([:positive])}",
        name: "#{key} #{suffix}",
        type: type,
        sub_type: suffix,
        active: true
      },
      tenant: context.tenant.id,
      authorize?: false
    )
  end

  defp tenant_get!(tenant_id, resource, id) do
    Repo.with_tenant(tenant_id, fn -> Repo.get_by!(resource, id: id, tenant_id: tenant_id) end)
  end

  defp tenant_count(tenant_id, resource) do
    Repo.with_tenant(tenant_id, fn ->
      resource
      |> where([record], record.tenant_id == ^tenant_id)
      |> Repo.aggregate(:count, :id)
    end)
  end

  defp assert_semantic_mutation!(tenant_id, expense_id, action, operation) do
    mutation =
      CanonicalMutation
      |> Ash.Query.filter(document_id == ^expense_id)
      |> Ash.read!(tenant: tenant_id, authorize?: false)
      |> Enum.find(&(&1.command["semantic_action"] == action))

    version = tenant_get!(tenant_id, CanonicalVersion, mutation.result_version_id)
    assert mutation.operation == operation
    assert mutation.command_codec_version == 5
    assert mutation.command["hook_execution"] == mutation.read_set["hook_execution"]

    assert mutation.command["hook_execution"]["selection"]["execution_surface"] ==
             "not_hook_capable"

    assert version.mutation_id == mutation.id
  end
end
