# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ImportJobAuthorizationTest do
  use BackfillWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Backfill.Accounts.Authentication
  alias Backfill.AccountsFixtures
  alias Backfill.Domains.Import
  alias Backfill.Repo

  for {event, initial, expected} <- [
        {"pause", :running, :paused},
        {"resume", :paused, :pending},
        {"cancel", :running, :cancelled}
      ],
      role <- [:viewer, :member] do
    test "#{role} import #{event} respects write permission", %{conn: conn} do
      {user, tenant, _membership} =
        AccountsFixtures.user_with_tenant_fixture(%{role: unquote(role)})

      job =
        Import.create_import_job!(
          %{
            connector: "mercury",
            connection_id: "authorization-test",
            stream: "bank_transactions",
            status: unquote(initial)
          },
          tenant: tenant.id,
          authorize?: false
        )

      token = Authentication.generate_session_token(user)
      conn = init_test_session(conn, %{"user_token" => token, "current_tenant_id" => tenant.id})
      {:ok, view, _html} = live(conn, "/imports/#{job.id}")

      if unquote(role) == :viewer do
        refute has_element?(view, ~s(button[phx-click="#{unquote(event)}"]))
      else
        assert has_element?(view, ~s(button[phx-click="#{unquote(event)}"]))
      end

      # Invoke the event directly so the assertion covers server authorization.
      html = render_click(view, unquote(event), %{})
      persisted = Import.get_import_job!(job.id, tenant: tenant.id, authorize?: false)

      if unquote(role) == :viewer do
        assert html =~ "Failed to #{unquote(event)} import"
        assert persisted.status == unquote(initial)
        assert persisted.paused_at == job.paused_at
        assert persisted.completed_at == job.completed_at
      else
        assert persisted.status == unquote(expected)
      end

      queued? =
        Repo.exists?(
          from(j in Oban.Job,
            where:
              j.worker == "Backfill.Workers.ImportWorker" and
                fragment("?->>'import_job_id'", j.args) == ^job.id
          )
        )

      assert queued? == (unquote(role) == :member and unquote(event) == "resume")
    end
  end
end
