# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ConnectorDiagnosticsLiveTest do
  use BackfillWeb.ConnCase
  use Oban.Testing, repo: Backfill.Repo
  import Phoenix.LiveViewTest

  alias Backfill.Actor
  alias Backfill.Connectors.{Connections, Imports}

  setup [:register_and_log_in_user]

  test "native connection list queues imports with pinned identity and shows durable history",
       context do
    actor = Actor.new(context.user, context.tenant, context.tenant_user)

    params = %{
      "label" => "Cards",
      "enabled" => true,
      "secrets" => %{"api_token" => "synthetic-token"},
      "settings" => %{},
      "streams" => %{"bank_transactions" => %{"enabled" => true, "schedule" => ""}}
    }

    assert {:ok, connection} =
             Connections.create(context.tenant.id, "mercury", params, actor: actor)

    {:ok, view, _} = live(context.conn, ~p"/connectors")
    assert has_element?(view, "a[href='/connectors/#{connection.id}/edit']")
    assert has_element?(view, "#run-#{connection.id}-bank_transactions")
    view |> element("#run-#{connection.id}-bank_transactions") |> render_click()
    assert_enqueued(worker: Backfill.Workers.ImportWorker)
    {:ok, history, _} = live(context.conn, ~p"/connectors/diagnostics/#{connection.id}")
    assert has_element?(history, "#connector-imports article")
    assert has_element?(history, "#connector-diagnostics-title")
  end

  test "history retains archived connection IDs and imported evidence", context do
    actor = Actor.new(context.user, context.tenant, context.tenant_user)

    params = %{
      "label" => "Cards",
      "enabled" => true,
      "secrets" => %{"api_token" => "synthetic-token"},
      "settings" => %{},
      "streams" => %{"bank_transactions" => %{"enabled" => true, "schedule" => ""}}
    }

    assert {:ok, connection} =
             Connections.create(context.tenant.id, "mercury", params, actor: actor)

    assert {:ok, _job, nil} =
             Imports.enqueue(context.tenant.id, connection.id, "bank_transactions",
               start: false,
               actor: actor
             )

    assert {:ok, _} = Connections.delete(context.tenant.id, connection.id, actor: actor)
    {:ok, view, _} = live(context.conn, ~p"/connectors/diagnostics/#{connection.id}")
    assert has_element?(view, "#connector-imports article")
  end
end
