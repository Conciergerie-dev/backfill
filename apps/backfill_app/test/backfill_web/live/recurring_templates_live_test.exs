# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.RecurringTemplatesLiveTest do
  use BackfillWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Backfill.Domains.Finance

  setup [:register_and_log_in_user]

  test "renders the recurring templates page", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/recurring-templates")

    assert html =~ "Recurring"
    refute html =~ "New Template"
    refute html =~ "Payload JSON"
  end

  test "pauses and resumes a template", %{conn: conn, tenant: tenant} do
    {:ok, template} =
      Finance.create_recurring_template(
        %{
          name: "Monthly Service",
          entity_type: :invoice,
          mode: :scheduled,
          schedule: "0 9 1 * *",
          payload: %{
            "customer_name" => "Acme",
            "currency" => "USD",
            "total_amount" => "120.00",
            "lines" => [
              %{"amount" => "120.00", "description" => "Monthly service"}
            ]
          }
        },
        tenant: tenant.id,
        authorize?: false
      )

    {:ok, view, html} = live(conn, ~p"/recurring-templates")

    assert html =~ "Monthly Service"
    assert html =~ "Monthly on day 1 at 09:00 UTC"
    assert html =~ "USD 120.00"

    view
    |> element("#recurring-template-#{template.id} button", "Pause")
    |> render_click()

    {:ok, paused} =
      Finance.get_recurring_template(template.id, tenant: tenant.id, authorize?: false)

    refute paused.active

    view
    |> element("#recurring-template-#{template.id} button", "Resume")
    |> render_click()

    {:ok, resumed} =
      Finance.get_recurring_template(template.id, tenant: tenant.id, authorize?: false)

    assert resumed.active

    assert {:ok, [_template]} =
             Finance.list_recurring_templates(tenant: tenant.id, authorize?: false)
  end

  test "shows an empty review table when nothing is scheduled", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/recurring-templates")

    assert html =~ "No recurring transactions"
  end
end
