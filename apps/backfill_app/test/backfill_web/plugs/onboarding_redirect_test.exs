# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.OnboardingRedirectTest do
  use BackfillWeb.ConnCase, async: false

  import Backfill.TenantsFixtures

  alias Backfill.AccountsFixtures
  alias BackfillWeb.Plugs.OnboardingRedirect

  describe "call/2" do
    test "redirects when tenant needs onboarding", %{conn: conn} do
      tenant = tenant_fixture(%{onboarding_step: :welcome})

      conn =
        conn
        |> log_in_to_company(tenant)
        |> Map.put(:request_path, "/dashboard")
        |> OnboardingRedirect.call([])

      assert conn.halted
      assert redirected_to(conn) == "/onboarding"
    end

    test "passes through when onboarding complete", %{conn: conn} do
      tenant = tenant_fixture(%{onboarding_step: :complete})

      # tenant_fixture creates with onboarding_step: :complete but
      # onboarding_completed_at may be nil — set it explicitly
      {:ok, tenant} =
        Backfill.Tenants.update_tenant(tenant, %{onboarding_completed_at: DateTime.utc_now()})

      conn =
        conn
        |> log_in_to_company(tenant)
        |> Map.put(:request_path, "/dashboard")
        |> OnboardingRedirect.call([])

      refute conn.halted
    end

    test "skips redirect for skip paths", %{conn: conn} do
      tenant = tenant_fixture(%{onboarding_step: :welcome})

      skip_paths = [
        "/onboarding",
        "/onboarding/welcome",
        "/log-in",
        "/v1/foo",
        "/webhooks/stripe/xyz",
        "/mcp"
      ]

      for path <- skip_paths do
        test_conn =
          conn
          |> log_in_to_company(tenant)
          |> Map.put(:request_path, path)
          |> OnboardingRedirect.call([])

        refute test_conn.halted, "Expected #{path} to skip redirect"
      end
    end

    test "a tenant ID in the session cannot select onboarding for an unauthenticated request", %{
      conn: conn
    } do
      tenant = tenant_fixture(%{onboarding_step: :welcome})

      conn =
        conn
        |> Plug.Test.init_test_session(%{tenant_id: tenant.id})
        |> Map.put(:request_path, "/dashboard")
        |> OnboardingRedirect.call([])

      refute conn.halted
    end
  end

  defp log_in_to_company(conn, tenant) do
    {user, tenant, membership} = AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})
    log_in_user(conn, user, tenant, membership)
  end
end
