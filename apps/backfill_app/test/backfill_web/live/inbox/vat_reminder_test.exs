# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.InboxLive.VatReminderTest do
  use BackfillWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Backfill.DocumentReviewFixtures
  alias Backfill.Domains.Inbox
  alias Backfill.Repo

  setup [:register_and_log_in_user]

  @reminder "#inbox-vat-unset"

  defp document(tenant, changes \\ %{}) do
    {task, _upload} =
      DocumentReviewFixtures.document_task!(
        tenant,
        Map.merge(
          %{
            "document_type" => "invoice",
            "vendor_name" => "Pocket",
            "customer_name" => tenant.name,
            "total_amount" => 123.3,
            "subtotal" => 102.75,
            "tax_amount" => 20.55
          },
          changes
        )
      )

    task
  end

  defp reminder?(conn, path \\ "/inbox") do
    {:ok, view, _html} = live(conn, path)
    has_element?(view, @reminder)
  end

  test "a purchase with VAT to review points to the missing setting", %{
    conn: conn,
    tenant: tenant
  } do
    refute reminder?(conn)
    task = document(tenant)

    {:ok, view, _html} = live(conn, "/inbox?type=errors")
    assert has_element?(view, "#{@reminder} a[href='/settings?tab=accounting']")

    Inbox.resolve_task!(task, %{}, tenant: tenant.id, authorize?: false)
    refute reminder?(conn, "/inbox?status=all")
  end

  test "nothing once the setting is chosen, whatever it is", %{conn: conn, tenant: tenant} do
    document(tenant)
    tenant |> Ecto.Changeset.change(vat_settings: %{"deduction" => "none"}) |> Repo.update!()
    refute reminder?(conn)
  end

  test "nothing for a purchase without VAT, nor for the company's own invoice", %{
    conn: conn,
    tenant: tenant
  } do
    document(tenant, %{"tax_amount" => 0, "vat_mention" => "reverse_charge"})
    document(tenant, %{"vendor_name" => tenant.name, "customer_name" => "Client"})
    refute reminder?(conn)
  end
end
