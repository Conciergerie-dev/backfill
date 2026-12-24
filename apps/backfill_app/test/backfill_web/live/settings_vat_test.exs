# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.SettingsLive.VatSettingsTest do
  use BackfillWeb.ConnCase
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Backfill.Domains.Ledger
  alias Backfill.Resources.Finance.Account
  alias Backfill.Tenants
  alias Backfill.Test.TenantRecords
  alias Backfill.Workers.QontoAutomationWorker

  setup [:register_and_log_in_user]

  setup %{tenant: tenant} do
    Backfill.Repo.put_tenant(tenant.id)
    :ok
  end

  defp submit(view, params) do
    view |> form("#vat-settings-form", %{"vat" => params}) |> render_submit()
  end

  defp codes(tenant) do
    TenantRecords.all(tenant.id, from(a in Account, where: a.code in ["44566", "44571"]))
    |> Enum.map(&{&1.code, &1.slot})
    |> Enum.sort()
  end

  test "an unset company says purchases with VAT cannot be posted", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/settings?tab=accounting")
    assert has_element?(view, "#vat-settings-unset")
  end

  test "partial 60 is saved and creates the VAT accounts", %{conn: conn, tenant: tenant} do
    {:ok, view, _html} = live(conn, ~p"/settings?tab=accounting")
    submit(view, %{"deduction" => "partial", "coefficient" => "60"})

    {:ok, updated} = Tenants.get_tenant(tenant.id)
    assert updated.vat_settings == %{"deduction" => "partial", "coefficient" => "60"}
    assert codes(tenant) == [{"44566", "tax_recoverable"}, {"44571", "tax"}]
    refute has_element?(view, "#vat-settings-unset")
  end

  test "none is saved without creating accounts", %{conn: conn, tenant: tenant} do
    {:ok, view, _html} = live(conn, ~p"/settings?tab=accounting")
    submit(view, %{"deduction" => "none"})

    {:ok, updated} = Tenants.get_tenant(tenant.id)
    assert updated.vat_settings == %{"deduction" => "none"}
    assert codes(tenant) == []
  end

  test "Qonto automation is off, previews, and keeps its date when saved again", context do
    {:ok, view, _html} = live(context.conn, ~p"/settings?tab=accounting")
    refute has_element?(view, "#automation-post_expenses[checked]")

    assert view |> element("#automation-preview") |> render_click() =~
             "0 expenses would be posted"

    refute has_element?(view, "#automation-run-existing")

    save = fn params ->
      view |> form("#automation-settings-form", %{"automation" => params}) |> render_submit()
      {:ok, tenant} = Tenants.get_tenant(context.tenant.id)
      tenant.automation_settings
    end

    assert %{"post_expenses" => since} = settings = save.(%{"post_expenses" => "true"})
    assert Map.keys(settings) == ["post_expenses"]
    assert %{"post_expenses" => ^since} = save.(%{"approve_documents" => "true"})
    assert %{"post_recognized" => _since} = save.(%{"post_recognized" => "true"})

    # Existing transactions only move on an explicit click, after the preview.
    view |> element("#automation-run-existing") |> render_click()

    assert_enqueued(
      worker: QontoAutomationWorker,
      args: %{tenant_id: context.tenant.id, existing: true}
    )
  end

  test "a coefficient out of range is refused", %{conn: conn, tenant: tenant} do
    {:ok, view, _html} = live(conn, ~p"/settings?tab=accounting")
    submit(view, %{"deduction" => "partial", "coefficient" => "120"})

    assert render(view) =~ "between 0 and 100"
    {:ok, updated} = Tenants.get_tenant(tenant.id)
    assert updated.vat_settings == %{}
  end

  test "a 44566 under another name keeps the setting and says how to fix it",
       %{conn: conn, tenant: tenant} do
    {:ok, _account} =
      Ledger.create_canonical_account(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "own-44566",
          code: "44566",
          name: "TVA récupérable",
          type: "asset",
          active: true
        },
        tenant: tenant.id,
        authorize?: false
      )

    {:ok, view, _html} = live(conn, ~p"/settings?tab=accounting")
    submit(view, %{"deduction" => "full"})

    assert render(view) =~ "Account 44566 exists under another name"
    {:ok, updated} = Tenants.get_tenant(tenant.id)
    assert updated.vat_settings == %{"deduction" => "full"}
  end
end
