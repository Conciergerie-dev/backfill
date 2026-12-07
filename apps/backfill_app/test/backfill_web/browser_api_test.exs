# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.BrowserApiTest do
  use BackfillWeb.ConnCase, async: false

  import Backfill.AccountsFixtures
  import Backfill.TenantsFixtures
  import Ecto.Query

  alias Backfill.Accounts
  alias Backfill.Accounts.{Authentication, UserToken}
  alias Backfill.{Repo, TokenSalts}
  alias BackfillWeb.BrowserApi
  alias BackfillWeb.Live.UserAuthHooks
  alias BackfillWeb.OnboardingLive
  alias Phoenix.LiveView.Lifecycle
  alias Phoenix.LiveView.Socket

  setup do
    {user, tenant, tenant_user} = user_with_tenant_fixture()
    session_token = Authentication.generate_session_token(user)
    token = BrowserApi.sign(user, tenant, tenant_user, session_token)

    %{
      user: user,
      tenant: tenant,
      tenant_user: tenant_user,
      session_token: session_token,
      token: token
    }
  end

  test "verifies a token bound to its active native session and membership", context do
    assert {:ok, %{tenant: tenant, tenant_user: tenant_user}} = BrowserApi.verify(context.token)
    assert tenant.id == context.tenant.id
    assert tenant_user.id == context.tenant_user.id
  end

  test "logout invalidates only tokens originating from that session", context do
    another_session = Authentication.generate_session_token(context.user)

    another_token =
      BrowserApi.sign(context.user, context.tenant, context.tenant_user, another_session)

    Authentication.delete_session_token(context.session_token)
    assert :error = BrowserApi.verify(context.token)
    assert {:ok, _} = BrowserApi.verify(another_token)
  end

  test "session revocation invalidates token-only banking requests", context do
    conn = context.conn |> put_req_header("x-backfill-browser-api-token", context.token)
    # Invalid account input reaches the controller only after authentication.
    assert conn |> post("/bank_feeds/fc_accounts_linked", %{}) |> json_response(400)
    Authentication.revoke_user_sessions(context.user)
    assert :error = BrowserApi.verify(context.token)
    assert conn |> post("/bank_feeds/fc_accounts_linked", %{}) |> json_response(401)
  end

  test "deactivation rejects browser tokens even if their session rows remain", context do
    context.user
    |> Ecto.Changeset.change(deactivated_at: DateTime.utc_now())
    |> Repo.update!()

    assert :error = BrowserApi.verify(context.token)
  end

  test "pending and deleted memberships reject an already issued token", context do
    Repo.with_tenant(context.tenant.id, fn ->
      from(m in "tenant_users", where: m.id == type(^context.tenant_user.id, :binary_id))
      |> Repo.update_all(set: [invite_status: "pending"])
    end)

    assert :error = BrowserApi.verify(context.token)

    Repo.with_tenant(context.tenant.id, fn ->
      from(m in "tenant_users", where: m.id == type(^context.tenant_user.id, :binary_id))
      |> Repo.delete_all()
    end)

    assert :error = BrowserApi.verify(context.token)
  end

  test "expired native sessions reject still-fresh browser tokens", context do
    from(t in UserToken, where: t.user_id == ^context.user.id)
    |> Repo.update_all(set: [inserted_at: DateTime.add(DateTime.utc_now(:second), -31, :day)])

    assert :error = BrowserApi.verify(context.token)
  end

  test "rejects another user's session binding", context do
    {other_user, _, _} = user_with_tenant_fixture()
    other_session = Authentication.generate_session_token(other_user)
    token = BrowserApi.sign(context.user, context.tenant, context.tenant_user, other_session)
    assert :error = BrowserApi.verify(token)
  end

  test "rejects a token with a membership from another tenant", context do
    other_tenant = tenant_fixture()

    {:ok, _user, _membership} =
      Accounts.create_tenant_user_for_user(context.user, other_tenant.id, :admin)

    token =
      Phoenix.Token.encrypt(BackfillWeb.Endpoint, TokenSalts.salt!(:browser_api), %{
        "user_id" => context.user.id,
        "tenant_id" => other_tenant.id,
        "tenant_user_id" => context.tenant_user.id,
        "session_token" => context.session_token
      })

    assert :error = BrowserApi.verify(token)
  end

  test "old unbound signed tokens are rejected", context do
    token =
      Phoenix.Token.sign(BackfillWeb.Endpoint, TokenSalts.salt!(:browser_api), %{
        "user_id" => context.user.id,
        "tenant_id" => context.tenant.id,
        "tenant_user_id" => context.tenant_user.id
      })

    assert :error = BrowserApi.verify(token)
  end

  test "missing session and unaccepted membership cannot mint tokens", context do
    assert is_nil(BrowserApi.sign(context.user, context.tenant, context.tenant_user, nil))

    assert is_nil(
             BrowserApi.sign(
               context.user,
               context.tenant,
               %{context.tenant_user | invite_status: :pending},
               context.session_token
             )
           )
  end

  describe "impersonation session binding" do
    setup context do
      admin = context.user |> Ecto.Changeset.change(is_system_admin: true) |> Repo.update!()
      {target, target_tenant, target_membership} = user_with_tenant_fixture()

      grant = impersonation_token(admin.id, target.id, target_tenant.id)

      token =
        BrowserApi.sign(target, target_tenant, target_membership, context.session_token, grant)

      %{
        admin: admin,
        target: target,
        target_tenant: target_tenant,
        target_membership: target_membership,
        impersonation_token: grant,
        impersonated_browser_token: token
      }
    end

    test "preserves target permissions and the real administrator's audit identity", context do
      assert {:ok, %{user: user, tenant: tenant, actor: actor}} =
               BrowserApi.verify(context.impersonated_browser_token)

      assert user.id == context.target.id
      assert tenant.id == context.target_tenant.id
      assert actor.user.id == context.target.id
      assert actor.impersonator.id == context.admin.id
      assert actor.role == context.target_membership.role
    end

    test "minting a fresh browser token cannot renew an expired impersonation grant", context do
      grant =
        impersonation_token(context.admin.id, context.target.id, context.target_tenant.id,
          signed_at: System.system_time(:second) - 901
        )

      token =
        BrowserApi.sign(
          context.target,
          context.target_tenant,
          context.target_membership,
          context.session_token,
          grant
        )

      assert :error = BrowserApi.verify(token)
    end

    test "revoking the administrator session rejects token-only banking calls", context do
      conn =
        context.conn
        |> put_req_header("x-backfill-browser-api-token", context.impersonated_browser_token)

      assert conn |> post("/bank_feeds/fc_accounts_linked", %{}) |> json_response(400)
      Authentication.delete_session_token(context.session_token)
      assert :error = BrowserApi.verify(context.impersonated_browser_token)
      assert conn |> post("/bank_feeds/fc_accounts_linked", %{}) |> json_response(401)
    end

    test "persisted administrator demotion rejects an already issued token", context do
      context.admin |> Ecto.Changeset.change(is_system_admin: false) |> Repo.update!()
      assert :error = BrowserApi.verify(context.impersonated_browser_token)
    end

    test "target deactivation rejects an already issued token", context do
      context.target
      |> Ecto.Changeset.change(deactivated_at: DateTime.utc_now())
      |> Repo.update!()

      assert :error = BrowserApi.verify(context.impersonated_browser_token)
    end

    test "target membership must still be accepted", context do
      Repo.with_tenant(context.target_tenant.id, fn ->
        from(m in "tenant_users", where: m.id == type(^context.target_membership.id, :binary_id))
        |> Repo.update_all(set: [invite_status: "pending"])
      end)

      assert :error = BrowserApi.verify(context.impersonated_browser_token)
    end

    test "rejects a grant for a different administrator, target or tenant", context do
      for {admin_id, target_id, tenant_id} <- [
            {Ecto.UUID.generate(), context.target.id, context.target_tenant.id},
            {context.admin.id, context.admin.id, context.target_tenant.id},
            {context.admin.id, context.target.id, context.tenant.id}
          ] do
        grant = impersonation_token(admin_id, target_id, tenant_id)

        token =
          BrowserApi.sign(
            context.target,
            context.target_tenant,
            context.target_membership,
            context.session_token,
            grant
          )

        assert :error = BrowserApi.verify(token)
      end
    end

    test "onboarding forwards the verified original grant from native authentication", context do
      socket = %Socket{
        assigns: %{__changed__: %{}, flash: %{}},
        private: %{live_temp: %{}, lifecycle: %Lifecycle{}}
      }

      session = %{
        "user_token" => context.session_token,
        "current_tenant_id" => context.tenant.id,
        "impersonation_token" => context.impersonation_token
      }

      assert {:cont, socket} = UserAuthHooks.on_mount(:require_auth, %{}, session, socket)
      assert socket.assigns.current_user.id == context.target.id
      assert socket.assigns.impersonation_token == context.impersonation_token
      assert {:ok, socket, _opts} = OnboardingLive.mount(%{}, session, socket)
      assert {:ok, %{actor: actor}} = BrowserApi.verify(socket.assigns.browser_api_token)
      assert actor.user.id == context.target.id
      assert actor.impersonator.id == context.admin.id
    end
  end

  defp impersonation_token(admin_id, target_id, tenant_id, opts \\ []) do
    Phoenix.Token.sign(
      BackfillWeb.Endpoint,
      TokenSalts.salt!(:impersonation),
      %{admin_id: admin_id, target_id: target_id, tenant_id: tenant_id},
      opts
    )
  end
end
