# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.EmailUnsubscribeControllerTest do
  use BackfillWeb.ConnCase

  import Backfill.AccountsFixtures
  import Backfill.TenantsFixtures

  alias Backfill.NotificationPreferences
  alias Backfill.Repo
  alias Backfill.TokenSalts
  alias BackfillWeb.Endpoint

  describe "signed confirmation" do
    setup do
      {user, tenant, _membership} = user_with_tenant_fixture()
      %{user: user, tenant: tenant}
    end

    test "GET renders a POST confirmation without changing preferences", %{
      conn: conn,
      user: user,
      tenant: tenant
    } do
      token = NotificationPreferences.unsubscribe_token(tenant.id, user.id, :operational)
      response = get(conn, ~p"/email/unsubscribe?token=#{token}")
      document = response |> html_response(200) |> LazyHTML.from_document()
      confirmation = LazyHTML.query(document, "#unsubscribe-confirmation")

      assert LazyHTML.attribute(confirmation, "method") == ["post"]
      assert LazyHTML.attribute(confirmation, "action") == ["/email/unsubscribe"]

      assert LazyHTML.attribute(LazyHTML.query(confirmation, "input[name=token]"), "value") == [
               token
             ]

      assert get_resp_header(response, "cache-control") == ["no-store"]
      assert NotificationPreferences.email_enabled?(tenant.id, user.id, :operational)

      confirmed = post(recycle(response), "/email/unsubscribe", %{token: token})
      assert html_response(confirmed, 200) =~ "unsubscribed"
      refute NotificationPreferences.email_enabled?(tenant.id, user.id, :operational)
    end

    test "HEAD does not unsubscribe", %{conn: conn, user: user, tenant: tenant} do
      token = NotificationPreferences.unsubscribe_token(tenant.id, user.id, :operational)
      response = head(conn, ~p"/email/unsubscribe?token=#{token}")

      assert response.status == 200
      assert response.resp_body == ""
      assert NotificationPreferences.email_enabled?(tenant.id, user.id, :operational)
    end

    test "mail-client one-click POST still unsubscribes each digest category", %{
      conn: conn,
      user: user,
      tenant: tenant
    } do
      for category <- [:digest_daily, :digest_weekly] do
        token = NotificationPreferences.unsubscribe_token(tenant.id, user.id, category)
        assert NotificationPreferences.email_enabled?(tenant.id, user.id, category)

        response =
          post(conn, ~p"/email/unsubscribe?token=#{token}", %{
            "List-Unsubscribe" => "One-Click"
          })

        assert html_response(response, 200) =~ "unsubscribed"
        refute NotificationPreferences.email_enabled?(tenant.id, user.id, category)
      end
    end

    test "POST rejects a tampered token without changing preferences", %{
      conn: conn,
      user: user,
      tenant: tenant
    } do
      token = NotificationPreferences.unsubscribe_token(tenant.id, user.id, :operational)
      response = post(conn, "/email/unsubscribe", %{token: token <> "tampered"})

      assert html_response(response, 400) =~ "unsubscribe link is no longer valid"
      assert NotificationPreferences.email_enabled?(tenant.id, user.id, :operational)
    end

    test "GET and POST reject an expired token without changing preferences", %{
      conn: conn,
      user: user,
      tenant: tenant
    } do
      token =
        Phoenix.Token.sign(
          Endpoint,
          TokenSalts.salt!(:email_unsubscribe),
          %{
            tenant_id: tenant.id,
            user_id: user.id,
            category: :operational
          },
          signed_at: System.system_time(:second) - 31 * 24 * 60 * 60
        )

      for method <- [:get, :post] do
        response =
          Phoenix.ConnTest.dispatch(conn, Endpoint, method, "/email/unsubscribe", %{token: token})

        assert html_response(response, 400) =~ "unsubscribe link is no longer valid"
        assert NotificationPreferences.email_enabled?(tenant.id, user.id, :operational)
      end
    end
  end

  describe "GET /email/unsubscribe" do
    test "rejects a correctly signed token for a removed category", %{conn: conn} do
      tenant = tenant_fixture()
      {user, _tenant, _tenant_user} = user_with_tenant_fixture(%{tenant: tenant})
      Repo.put_tenant(tenant.id)

      token =
        Phoenix.Token.sign(Endpoint, TokenSalts.salt!(:email_unsubscribe), %{
          tenant_id: tenant.id,
          user_id: user.id,
          category: :lifecycle
        })

      conn = get(conn, ~p"/email/unsubscribe?token=#{token}")

      assert html_response(conn, 400) =~ "unsubscribe link is no longer valid"
      refute NotificationPreferences.email_enabled?(tenant.id, user.id, :lifecycle)
    end

    test "rejects missing tokens", %{conn: conn} do
      conn = get(conn, ~p"/email/unsubscribe")

      assert html_response(conn, 400) =~ "unsubscribe link is no longer valid"
    end
  end
end
