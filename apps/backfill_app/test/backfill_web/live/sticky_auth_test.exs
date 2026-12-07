# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Live.StickyAuthTest do
  use BackfillWeb.ConnCase
  use Oban.Testing, repo: Backfill.Repo

  import Phoenix.LiveViewTest

  alias Backfill.Accounts.Authentication
  alias Backfill.AccountsFixtures
  alias Backfill.Domains.Import
  alias Backfill.Domains.Platform
  alias Backfill.Repo
  alias BackfillWeb.CommandPaletteLive
  alias BackfillWeb.UploadPanelLive
  alias Phoenix.LiveView.UploadEntry

  setup %{conn: conn} do
    {user, tenant, membership} = AccountsFixtures.user_with_tenant_fixture(%{role: :member})
    token = Authentication.generate_session_token(user)
    session = %{"user_token" => token, "current_tenant_id" => tenant.id}

    %{
      conn: init_test_session(conn, session),
      user: user,
      tenant: tenant,
      membership: membership,
      token: token,
      session: session
    }
  end

  for {panel, event} <- [{CommandPaletteLive, "open"}, {UploadPanelLive, "dismiss_all"}] do
    @panel panel
    @event event

    test "#{panel} requires a native token even if user and tenant IDs are supplied", ctx do
      session = %{"current_user_id" => ctx.user.id, "current_tenant_id" => ctx.tenant.id}

      assert {:error, {:redirect, %{to: "/log-in"}}} =
               live_isolated(clear_session(ctx.conn), @panel, session: session)
    end

    test "#{panel} rejects membership in another tenant", ctx do
      {_other_user, other_tenant, _membership} = AccountsFixtures.user_with_tenant_fixture()
      session = %{ctx.session | "current_tenant_id" => other_tenant.id}

      assert {:error, {:redirect, %{to: "/log-in"}}} =
               live_isolated(ctx.conn, @panel, session: session)
    end

    test "#{panel} rejects a revoked token on reconnect", ctx do
      Authentication.delete_session_token(ctx.token)

      assert {:error, {:redirect, %{to: "/log-in"}}} =
               live_isolated(ctx.conn, @panel, session: ctx.session)
    end

    test "#{panel} rejects an expired native token", ctx do
      Repo.query!(
        "UPDATE user_auth_tokens SET inserted_at = $1 WHERE user_id = $2 AND context = 'session'",
        [DateTime.add(DateTime.utc_now(:second), -31, :day), Ecto.UUID.dump!(ctx.user.id)]
      )

      assert {:error, {:redirect, %{to: "/log-in"}}} =
               live_isolated(ctx.conn, @panel, session: ctx.session)
    end

    test "#{panel} rechecks token revocation before an event", ctx do
      {:ok, view, _html} = live_isolated(ctx.conn, @panel, session: ctx.session)
      Authentication.delete_session_token(ctx.token)
      render_hook(view, @event, %{})
      assert_redirect(view, "/log-in")
    end

    test "#{panel} rejects a removed membership on reconnect", ctx do
      Platform.destroy_tenant_user!(ctx.membership, tenant: ctx.tenant.id, authorize?: false)

      assert {:error, {:redirect, %{to: "/log-in"}}} =
               live_isolated(ctx.conn, @panel, session: ctx.session)
    end

    test "#{panel} rechecks membership before an event without a logout broadcast", ctx do
      {:ok, view, _html} = live_isolated(ctx.conn, @panel, session: ctx.session)
      Repo.put_tenant(ctx.tenant.id)

      # Deliberately omit notifications to exercise the event-time database check.
      Repo.query!("DELETE FROM tenant_users WHERE id = $1", [Ecto.UUID.dump!(ctx.membership.id)])

      render_hook(view, @event, %{})
      assert_redirect(view, "/log-in")
    end

    test "#{panel} rechecks user deactivation before an event", ctx do
      {:ok, view, _html} = live_isolated(ctx.conn, @panel, session: ctx.session)

      ctx.user
      |> Ecto.Changeset.change(deactivated_at: DateTime.utc_now())
      |> Repo.update!()

      render_hook(view, @event, %{})
      assert_redirect(view, "/log-in")
    end

    test "#{panel} disconnects on a force logout notification", ctx do
      {:ok, view, _html} = live_isolated(ctx.conn, @panel, session: ctx.session)

      Phoenix.PubSub.broadcast(
        Backfill.PubSub,
        "user:#{ctx.user.id}",
        {:force_logout, ctx.user.id}
      )

      assert_redirect(view, "/log-in")
    end
  end

  test "viewer can search but cannot mount the upload panel", ctx do
    Platform.update_tenant_user!(ctx.membership, %{role: :viewer},
      tenant: ctx.tenant.id,
      authorize?: false
    )

    assert {:ok, view, _html} =
             live_isolated(ctx.conn, CommandPaletteLive, session: ctx.session)

    assert render_hook(view, "open", %{}) =~ "Search for anything"

    assert {:error, {:redirect, %{to: "/log-in"}}} =
             live_isolated(ctx.conn, UploadPanelLive, session: ctx.session)
  end

  test "upload panel assigns the authenticated actor and stops revoked upload progress", ctx do
    {:ok, view, _html} = live_isolated(ctx.conn, UploadPanelLive, session: ctx.session)
    socket = :sys.get_state(view.pid).socket
    assert socket.assigns.actor.user.id == ctx.user.id
    assert socket.assigns.actor.tenant.id == ctx.tenant.id
    assert socket.assigns.actor.role == :member

    progress = socket.assigns.uploads.document.progress_event
    Authentication.delete_session_token(ctx.token)

    # Progress callbacks run outside handle_event hooks. A completed entry must
    # be rejected before any attempt to consume its file, create a row, or enqueue.
    entry = %UploadEntry{ref: "revoked", done?: true, client_name: "receipt.pdf", progress: 100}
    assert {:noreply, denied_socket} = progress.(:document, entry, socket)
    assert {:redirect, %{to: "/log-in"}} = denied_socket.redirected
    assert denied_socket.assigns.extractions == %{}
    assert Import.list_uploads!(nil, nil, %{}, tenant: ctx.tenant.id, authorize?: false) == []
    assert all_enqueued(worker: Backfill.Workers.DocumentExtractionWorker) == []
  end

  test "upload progress checks the current role after a demotion", ctx do
    {:ok, view, _html} = live_isolated(ctx.conn, UploadPanelLive, session: ctx.session)
    socket = :sys.get_state(view.pid).socket
    progress = socket.assigns.uploads.document.progress_event
    Repo.put_tenant(ctx.tenant.id)

    Repo.query!("UPDATE tenant_users SET role = 'viewer' WHERE id = $1", [
      Ecto.UUID.dump!(ctx.membership.id)
    ])

    entry = %UploadEntry{ref: "demoted", done?: true, client_name: "receipt.pdf", progress: 100}
    assert {:noreply, denied_socket} = progress.(:document, entry, socket)
    assert {:redirect, %{to: "/log-in"}} = denied_socket.redirected
    assert denied_socket.assigns.extractions == %{}
    assert Import.list_uploads!(nil, nil, %{}, tenant: ctx.tenant.id, authorize?: false) == []
    assert all_enqueued(worker: Backfill.Workers.DocumentExtractionWorker) == []
  end
end
