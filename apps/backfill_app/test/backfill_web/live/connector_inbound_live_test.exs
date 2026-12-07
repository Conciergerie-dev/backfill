# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ConnectorInboundLiveTest do
  use BackfillWeb.ConnCase
  use Oban.Testing, repo: Backfill.Repo

  import Phoenix.LiveViewTest

  alias Backfill.{AccountsFixtures, Actor, Repo}
  alias Backfill.Connectors.Connections
  alias Backfill.Domains.{Import, Platform}
  alias Backfill.Workers.ImportWorker

  setup [:register_and_log_in_user]

  test "lists native connections with settings, history and enabled stream controls", context do
    connection = insert_connection(context)
    {:ok, view, _html} = live(context.conn, ~p"/connectors")

    assert has_element?(view, "#connectors-title", "Connectors")
    assert has_element?(view, "#connections-#{connection.id}", connection.label)
    assert has_element?(view, "a[href='/connectors/#{connection.id}/edit']", "Settings")

    assert has_element?(
             view,
             "a[href='/connectors/diagnostics/#{connection.id}']",
             "Import history"
           )

    assert has_element?(view, "#run-#{connection.id}-bank_transactions")
    refute has_element?(view, "#run-#{connection.id}-credit_accounts")
  end

  test "starting a native stream queues an import pinned to the canonical connection", context do
    connection = insert_connection(context)
    {:ok, view, _html} = live(context.conn, ~p"/connectors")

    assert view
           |> element("#run-#{connection.id}-bank_transactions")
           |> render_click() =~ "Import queued"

    assert [job] =
             Import.list_imports_by_connection!("mercury", connection.connection_id,
               tenant: context.tenant.id,
               authorize?: false
             )

    assert job.stream == "bank_transactions"
    assert job.job_type == :manual
    assert job.status == :pending
    assert job.config["source"] == "native_connector"
    assert job.config["nativeConnectionId"] == connection.id
    assert is_map(job.config["nativeImplementation"])

    assert_enqueued(
      worker: ImportWorker,
      args: %{"tenant_id" => context.tenant.id, "import_job_id" => job.id}
    )
  end

  test "disabled connections remain visible but cannot start imports", context do
    connection = insert_connection(context, %{"enabled" => false})
    {:ok, view, _html} = live(context.conn, ~p"/connectors")

    assert has_element?(view, "#connections-#{connection.id}", "Disabled")
    refute has_element?(view, "#run-#{connection.id}-bank_transactions")

    assert render_click(view, "run_stream", %{
             "id" => connection.id,
             "stream" => "bank_transactions"
           }) =~ "Unable to start this import"

    refute_enqueued(worker: ImportWorker)
  end

  test "disabled and undeclared streams cannot be started by a forged event", context do
    connection = insert_connection(context)
    {:ok, view, _html} = live(context.conn, ~p"/connectors")

    for stream <- ["credit_accounts", "invoices"] do
      assert render_click(view, "run_stream", %{"id" => connection.id, "stream" => stream}) =~
               "Unable to start this import"
    end

    assert [] =
             Import.list_imports_by_connection!("mercury", connection.connection_id,
               tenant: context.tenant.id,
               authorize?: false
             )

    refute_enqueued(worker: ImportWorker)
  end

  test "members can view connections and history but cannot queue imports", context do
    {user, tenant, tenant_user, _actor} = AccountsFixtures.member_fixture()
    member_context = %{context | user: user, tenant: tenant, tenant_user: tenant_user}
    connection = insert_connection(member_context, %{}, authorize?: false)
    conn = log_in_user(context.conn, user, tenant, tenant_user)
    {:ok, view, _html} = live(conn, ~p"/connectors")

    assert has_element?(view, "#connections-#{connection.id}", connection.label)
    assert has_element?(view, "a[href='/connectors/diagnostics/#{connection.id}']")
    refute has_element?(view, "a[href='/connectors/#{connection.id}/edit']")
    refute has_element?(view, "a[href='/connectors/catalog']")
    refute has_element?(view, "button[phx-click=run_stream]")

    assert render_click(view, "run_stream", %{
             "id" => connection.id,
             "stream" => "bank_transactions"
           }) =~ "Unable to start this import"

    refute_enqueued(worker: ImportWorker)
  end

  test "another tenant's connections cannot be listed or imported", context do
    {user, tenant, tenant_user, _actor} = AccountsFixtures.admin_fixture()
    other_context = %{context | user: user, tenant: tenant, tenant_user: tenant_user}
    connection = insert_connection(other_context)
    {:ok, view, _html} = live(context.conn, ~p"/connectors")

    assert has_element?(view, "#connectors-empty")
    refute has_element?(view, "#connections-#{connection.id}")

    assert render_click(view, "run_stream", %{
             "id" => connection.id,
             "stream" => "bank_transactions"
           }) =~ "Unable to start this import"

    refute_enqueued(worker: ImportWorker)
  end

  test "shows registered native connections and excludes CSV and API pseudo-connections",
       context do
    connection = insert_connection(context)

    for connector <- ["api", "csv_upload", "csv_export"] do
      Platform.create_connection!(
        %{connector: connector, connection_id: "default", label: "Hidden #{connector}"},
        tenant: context.tenant.id,
        authorize?: false
      )
    end

    {:ok, view, _html} = live(context.conn, ~p"/connectors")
    assert has_element?(view, "#connections-#{connection.id}", connection.label)
    refute has_element?(view, "#connections section", "Hidden")
  end

  defp insert_connection(context, overrides \\ %{}, opts \\ []) do
    Repo.put_tenant(context.tenant.id)

    params = %{
      "connection_id" => "primary",
      "label" => "Mercury primary",
      "enabled" => true,
      "settings" => %{},
      "secrets" => %{"api_token" => "synthetic-token"},
      "streams" => %{
        "credit_accounts" => %{"enabled" => false, "schedule" => ""},
        "bank_transactions" => %{"enabled" => true, "schedule" => ""}
      }
    }

    opts =
      if Keyword.get(opts, :authorize?, true) do
        [actor: Actor.new(context.user, context.tenant, context.tenant_user)]
      else
        []
      end

    assert {:ok, connection} =
             Connections.create(
               context.tenant.id,
               "mercury",
               Map.merge(params, overrides),
               opts
             )

    connection
  end
end
