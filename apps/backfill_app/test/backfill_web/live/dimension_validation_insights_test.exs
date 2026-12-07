# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.DimensionValidationInsightsTest do
  use BackfillWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Backfill.{Actor, DataCase, Repo, TenantsFixtures}
  alias Backfill.Domains.{Import, Ledger}
  alias Backfill.Ledger.Reports.DimensionStats

  # Custom dimensions are unlisted. Exercise the actual view with the authenticated
  # session hooks until the page has a production route again.
  defmodule Page do
    use Phoenix.LiveView
    alias BackfillWeb.DimensionDefinitionsLive

    on_mount({BackfillWeb.Live.UserAuthHooks, :require_auth})
    on_mount({BackfillWeb.Live.ScopeContext, :inject_scope})

    @impl true
    defdelegate mount(params, session, socket), to: DimensionDefinitionsLive
    @impl true
    defdelegate handle_event(event, params, socket), to: DimensionDefinitionsLive
    @impl true
    defdelegate render(assigns), to: DimensionDefinitionsLive
  end

  setup [:register_and_log_in_user]

  test "opening validation insights counts and lists only this company's dimension issues", %{
    conn: conn,
    tenant: tenant
  } do
    other = TenantsFixtures.tenant_fixture()

    for {company, reason, details, status} <- [
          {tenant, "Unknown dimension region", %{}, :open},
          {tenant, "Missing required key", %{"dimension_errors" => ["department"]}, :resolved},
          {tenant, "Invalid currency", %{}, :open},
          {other, "Other company's dimension issue", %{}, :open}
        ] do
      Import.create_quarantine_record!(
        %{
          tenant_id: company.id,
          workflow: "inbound.invoice",
          payload: %{},
          reason: reason,
          details: details,
          status: status
        },
        tenant: company.id,
        authorize?: false
      )
    end

    Ledger.create_dimension_definition!(
      %{tenant_id: tenant.id, key: "region", label: "Region", type: :string},
      tenant: tenant.id,
      actor: conn.assigns.actor
    )

    DataCase.with_rls_role(fn ->
      {:ok, view, _html} = live_isolated(conn, Page, session: get_session(conn))
      render_async(view)
      Repo.clear_tenant()
      assert is_nil(Repo.current_tenant_id())

      refute has_element?(view, "#validation-insights-panel")
      view |> element("#toggle-validation-insights-btn") |> render_click()

      assert has_element?(view, "#validation-insights-panel", ~r/1\s*Open Issues/)
      assert has_element?(view, "#validation-insights-panel", ~r/1\s*Active Dimensions/)
      assert has_element?(view, "#validation-insights-panel", "Unknown dimension region")
      assert has_element?(view, "#validation-insights-panel", "Missing required key")
      refute has_element?(view, "#validation-insights-panel", "Invalid currency")
      refute has_element?(view, "#validation-insights-panel", "Other company's dimension issue")
      assert is_nil(Repo.current_tenant_id())
    end)
  end

  test "report reads require finance access in the selected tenant", %{conn: conn, tenant: tenant} do
    other = TenantsFixtures.tenant_fixture()
    unprivileged = Actor.for_api_client(tenant, scopes: [])

    for report <- [
          &DimensionStats.get_stats/2,
          &DimensionStats.get_dimension_quarantine_records/2,
          &DimensionStats.find_unknown_dimension_keys/2
        ] do
      assert_raise Ash.Error.Forbidden, fn -> report.(other.id, actor: conn.assigns.actor) end
      assert_raise Ash.Error.Forbidden, fn -> report.(tenant.id, actor: unprivileged) end
    end
  end
end
