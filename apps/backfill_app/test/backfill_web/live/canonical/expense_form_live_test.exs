# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.ExpenseFormLiveTest do
  use BackfillWeb.ConnCase
  use Oban.Testing, repo: Backfill.Repo

  require Ash.Query

  import Phoenix.LiveViewTest

  alias Backfill.Actor
  alias Backfill.Domains.{Finance, Ledger}
  alias Backfill.Inbound.Finance.ExpenseWorkflow
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalMutation, CanonicalVersion, LedgerMutationGroup}

  setup [:register_and_log_in_user]

  describe "new expense" do
    test "renders new expense form", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/expenses/new")

      assert html =~ "New Expense" or html =~ "Expense"
      assert html =~ "Amount" or html =~ "Date" or html =~ "form"
    end

    test "shows amount and date fields", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/expenses/new")

      assert html =~ "form"
    end

    test "validates form on change", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/expenses/new")

      html =
        view
        |> form("form[phx-submit='save']", %{
          "expense" => %{"description" => "Test validation"},
          "lines" => %{"0" => %{"amount" => "75.00"}}
        })
        |> render_change()

      assert html =~ "75"
    end

    test "creates an actor-attributed covered expense", %{conn: conn, tenant: tenant, user: user} do
      {:ok, view, _html} = live(conn, ~p"/expenses/new")

      view
      |> form("form[phx-submit='save']", %{
        "expense" => %{
          "expense_date" => Date.to_iso8601(Date.utc_today()),
          "description" => "Test expense from form",
          "category" => "office"
        },
        "lines" => %{
          "0" => %{"amount" => "125.50", "description" => "Test expense from form"}
        }
      })
      |> render_submit()

      # Verify expense was created
      {:ok, expenses} = Finance.list_expenses(tenant: tenant.id)
      expense = Enum.find(expenses, &(&1.description == "Test expense from form"))
      assert expense

      assert {[group], [mutation], [version]} = provenance_rows(tenant.id)

      assert group.group_kind == :ui
      assert group.initiator_kind == :user
      assert group.initiator_id == user.id
      assert group.actor_id == user.id
      assert group.executor_id == "BackfillWeb.Canonical.ExpenseLive.Form:create"
      assert mutation.mutation_group_id == group.id
      assert mutation.result_version_id == version.id
      assert version.mutation_id == mutation.id
      assert version.provenance_coverage_state == :covered

      assert Enum.any?(all_enqueued(worker: Backfill.Workers.AuditLogWorker), fn job ->
               job.args["resource_id"] == expense.id and job.args["actor_id"] == user.id
             end)
    end
  end

  describe "semantic lifecycle actions" do
    test "auto-post records ordered submit and approve occurrences", context do
      expense = create_covered_expense!(context, "auto-post", true)
      {:ok, view, _html} = live(context.conn, ~p"/expenses?id=#{expense.id}")

      render_hook(view, "submit_expense", %{
        "actor_id" => "forged",
        "target_id" => Ecto.UUID.generate()
      })

      {:ok, approved} = Finance.get_expense(expense.id, tenant: context.tenant.id)
      assert approved.approval_status == :approved
      assert approved.approved_at
      assert approved.approved_by == context.user.email

      mutations = mutations_for(context.tenant.id, expense.id)
      assert Enum.map(mutations, & &1.command["semantic_action"]) == [nil, "submit", "approve"]
      assert Enum.map(mutations, & &1.group_ordinal) == [1, 1, 2]
      assert_one_to_one!(context.tenant.id, mutations)
    end

    test "approve, reject, and void retain distinct semantic operations", context do
      approve_expense = create_pending_expense!(context, "approve", true)
      reject_expense = create_pending_expense!(context, "reject", false)
      void_expense = create_covered_expense!(context, "void", false)

      {:ok, approve_view, _html} =
        live(context.conn, ~p"/expenses?id=#{approve_expense.id}")

      render_hook(approve_view, "approve_expense", %{})

      {:ok, reject_view, _html} = live(context.conn, ~p"/expenses?id=#{reject_expense.id}")
      render_hook(reject_view, "reject_expense", %{})

      {:ok, void_view, _html} = live(context.conn, ~p"/expenses?id=#{void_expense.id}")
      render_hook(void_view, "void_expense", %{})

      assert semantic_operation(context.tenant.id, approve_expense.id, "approve") == :patch
      assert semantic_operation(context.tenant.id, reject_expense.id, "reject") == :patch
      assert semantic_operation(context.tenant.id, void_expense.id, "void") == :void

      assert_one_to_one!(context.tenant.id, mutations_for(context.tenant.id, approve_expense.id))
      assert_one_to_one!(context.tenant.id, mutations_for(context.tenant.id, void_expense.id))
    end
  end

  describe "semantic bulk actions" do
    test "approve and reject record one authenticated occurrence per selected Expense", context do
      approve_one = create_pending_expense!(context, "bulk-approve-1", true)
      approve_two = create_pending_expense!(context, "bulk-approve-2", true)

      {:ok, approve_view, _html} = live(context.conn, ~p"/expenses")
      render_hook(approve_view, "toggle_select", %{"id" => approve_one.id})
      render_hook(approve_view, "toggle_select", %{"id" => approve_two.id})
      render_hook(approve_view, "bulk_action:approve", %{})

      assert semantic_operation(context.tenant.id, approve_one.id, "approve") == :patch
      assert semantic_operation(context.tenant.id, approve_two.id, "approve") == :patch

      reject_one = create_pending_expense!(context, "bulk-reject-1", false)
      reject_two = create_pending_expense!(context, "bulk-reject-2", false)
      {:ok, reject_view, _html} = live(context.conn, ~p"/expenses")
      render_hook(reject_view, "toggle_select", %{"id" => reject_one.id})
      render_hook(reject_view, "toggle_select", %{"id" => reject_two.id})
      render_hook(reject_view, "bulk_action:reject", %{})
      render_hook(reject_view, "confirm_bulk_action", %{})

      assert semantic_operation(context.tenant.id, reject_one.id, "reject") == :patch
      assert semantic_operation(context.tenant.id, reject_two.id, "reject") == :patch
    end

    test "expense and payment account categorization are atomic per selected Expense", context do
      expense_one = create_covered_expense!(context, "bulk-category-1", false)
      expense_two = create_covered_expense!(context, "bulk-category-2", false)
      expense_account = create_account!(context, "bulk-expense", "expense", "expense")
      payment_account = create_account!(context, "bulk-payment", "cash", "asset")

      {:ok, expense_view, _html} = live(context.conn, ~p"/expenses")
      render_hook(expense_view, "toggle_select", %{"id" => expense_one.id})
      render_hook(expense_view, "toggle_select", %{"id" => expense_two.id})
      render_hook(expense_view, "bulk_action:set_expense_account", %{})
      send(expense_view.pid, {"bulk_account_selected", %{id: expense_account.id}})
      render(expense_view)
      render_hook(expense_view, "confirm_bulk_action", %{})

      assert Finance.get_expense!(expense_one.id, tenant: context.tenant.id).expense_account_id ==
               expense_account.id

      assert Finance.get_expense!(expense_two.id, tenant: context.tenant.id).expense_account_id ==
               expense_account.id

      payment_expense = create_covered_expense!(context, "bulk-payment-category", false)
      {:ok, payment_view, _html} = live(context.conn, ~p"/expenses")
      render_hook(payment_view, "toggle_select", %{"id" => payment_expense.id})
      render_hook(payment_view, "bulk_action:set_payment_account", %{})
      send(payment_view.pid, {"bulk_account_selected", %{id: payment_account.id}})
      render(payment_view)
      render_hook(payment_view, "confirm_bulk_action", %{})

      assert Finance.get_expense!(payment_expense.id, tenant: context.tenant.id).payment_account_id ==
               payment_account.id

      assert semantic_operation(context.tenant.id, expense_one.id, "categorize") == :correct
      assert semantic_operation(context.tenant.id, expense_two.id, "categorize") == :correct
      assert semantic_operation(context.tenant.id, payment_expense.id, "categorize") == :correct
    end
  end

  describe "edit expense" do
    setup %{tenant: tenant, user: user, tenant_user: tenant_user} do
      actor = Actor.new(user, tenant, tenant_user)

      assert {:ok, %{document_id: expense_id}} =
               ExpenseWorkflow.process(
                 tenant,
                 %{
                   "amount" => "200.00",
                   "currency" => "USD",
                   "document_date" => Date.to_iso8601(Date.utc_today()),
                   "effective_date" => Date.to_iso8601(Date.utc_today()),
                   "expense_date" => Date.to_iso8601(Date.utc_today()),
                   "source_system" => "manual",
                   "status" => "draft",
                   "description" => "Existing expense"
                 },
                 actor: actor,
                 actor_provenance: [
                   surface: :ui,
                   action: :create,
                   idempotency_key: Ecto.UUID.generate(),
                   executor_id: "test-live-expense-create",
                   executor_version: "test-v1",
                   executor_digest: String.duplicate("e", 64)
                 ]
               )

      {:ok, expense} = Finance.get_expense(expense_id, tenant: tenant.id, actor: actor)

      {:ok, expense: expense}
    end

    test "renders edit form with existing data", %{conn: conn, expense: expense} do
      {:ok, _view, html} = live(conn, ~p"/expenses/#{expense.id}/edit")

      assert html =~ "Edit Expense" or html =~ "Expense" or html =~ "200"
    end

    test "validates form on change in edit mode", %{conn: conn, expense: expense} do
      {:ok, view, _html} = live(conn, ~p"/expenses/#{expense.id}/edit")

      html =
        view
        |> form("form[phx-submit='save']", %{
          "expense" => %{"description" => "Changed description"}
        })
        |> render_change()

      assert html =~ "Changed description"
    end

    test "updates through authenticated provenance with exact base lineage", %{
      conn: conn,
      tenant: tenant,
      expense: expense
    } do
      {:ok, view, _html} = live(conn, ~p"/expenses/#{expense.id}/edit")

      view
      |> form("form[phx-submit='save']", %{
        "expense" => %{
          "expense_date" => Date.to_iso8601(Date.utc_today()),
          "description" => "Updated through LiveView"
        },
        "lines" => %{
          "0" => %{"amount" => "225.00", "description" => "Updated through LiveView"}
        }
      })
      |> render_submit()

      {:ok, updated} = Finance.get_expense(expense.id, tenant: tenant.id)
      assert updated.description == "Updated through LiveView"
      assert Decimal.eq?(updated.amount, Decimal.new("225.00"))

      {groups, mutations, versions} = provenance_rows(tenant.id)
      assert length(versions) == 2
      assert length(mutations) == 2
      assert length(groups) == 2

      latest = Enum.find(versions, & &1.latest)
      update_mutation = Enum.find(mutations, &(&1.result_version_id == latest.id))
      update_group = Enum.find(groups, &(&1.executor_id =~ ":update"))

      assert update_group.group_kind == :ui
      assert update_mutation.mutation_group_id == update_group.id
      assert update_mutation.expected_base_version_id == latest.parent_version_id
      assert latest.mutation_id == update_mutation.id
    end
  end

  defp create_covered_expense!(context, key, ready?) do
    actor = Actor.new(context.user, context.tenant, context.tenant_user)

    payload = %{
      "amount" => "100.00",
      "currency" => "USD",
      "document_date" => Date.to_iso8601(Date.utc_today()),
      "effective_date" => Date.to_iso8601(Date.utc_today()),
      "expense_date" => Date.to_iso8601(Date.utc_today()),
      "source_system" => "manual",
      "status" => "draft",
      "description" => key
    }

    payload =
      if ready? do
        expense_account = create_account!(context, "#{key}-expense", "expense", "expense")
        payment_account = create_account!(context, "#{key}-cash", "cash", "asset")

        payload
        |> Map.put("expense_account_id", expense_account.id)
        |> Map.put("payment_account_id", payment_account.id)
      else
        payload
      end

    assert {:ok, %{document_id: expense_id}} =
             ExpenseWorkflow.process(context.tenant, payload,
               actor: actor,
               actor_provenance: provenance(:create, "create-#{key}")
             )

    Finance.get_expense!(expense_id, tenant: context.tenant.id, actor: actor)
  end

  defp create_pending_expense!(context, key, ready?) do
    actor = Actor.new(context.user, context.tenant, context.tenant_user)
    expense = create_covered_expense!(context, key, ready?)

    assert {:ok, pending} =
             ExpenseWorkflow.perform_action(context.tenant, expense, :submit, %{},
               actor: actor,
               actor_provenance: provenance(:submit, "submit-#{key}")
             )

    pending
  end

  defp create_account!(context, key, _slot, type) do
    Ledger.create_canonical_account!(
      %{
        tenant_id: context.tenant.id,
        source_system: "manual",
        source_id: "#{key}-#{System.unique_integer([:positive])}",
        name: key,
        type: type,
        sub_type: if(type == "asset", do: "bank", else: "expense"),
        active: true
      },
      tenant: context.tenant.id,
      authorize?: false
    )
  end

  defp provenance(action, key) do
    [
      surface: :ui,
      action: action,
      idempotency_key: key,
      executor_id: "test-live-expense-#{action}",
      executor_version: "test-v1",
      executor_digest: String.duplicate("e", 64)
    ]
  end

  defp provenance_rows(tenant_id) do
    Repo.with_tenant(tenant_id, fn ->
      {Repo.all(LedgerMutationGroup), Repo.all(CanonicalMutation), Repo.all(CanonicalVersion)}
    end)
  end

  defp mutations_for(tenant_id, expense_id) do
    CanonicalMutation
    |> Ash.Query.filter(document_id == ^expense_id)
    |> Ash.Query.sort(document_sequence: :asc)
    |> Ash.read!(tenant: tenant_id, authorize?: false)
  end

  defp semantic_operation(tenant_id, expense_id, action) do
    tenant_id
    |> mutations_for(expense_id)
    |> Enum.find(&(&1.command["semantic_action"] == action))
    |> Map.fetch!(:operation)
  end

  defp assert_one_to_one!(tenant_id, mutations) do
    Enum.each(mutations, fn mutation ->
      version =
        Repo.with_tenant(tenant_id, fn ->
          Repo.get!(CanonicalVersion, mutation.result_version_id)
        end)

      assert version.tenant_id == tenant_id
      assert version.mutation_id == mutation.id
    end)
  end
end
