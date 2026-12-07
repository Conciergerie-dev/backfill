# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.PurchaseOrderLiveTest do
  use BackfillWeb.ConnCase

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Backfill.DocumentGraph
  alias Backfill.Domains.{Document, Ledger}
  alias Backfill.Repo
  alias Backfill.Resources.DocumentLine
  alias Backfill.TenantsFixtures
  alias BackfillWeb.Test.DocumentPosting

  setup [:register_and_log_in_user]

  test "shows the full purchase order create label", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/purchase-orders")

    assert html =~ "New Purchase Order"
  end

  for source <- [:document_lines, :version_payload] do
    @tag sandbox_isolation: "REPEATABLE READ"
    test "fulfills the edited purchase order from #{source} and reverses its bill", %{
      conn: conn,
      tenant: tenant
    } do
      opts = [tenant: tenant.id, actor: conn.assigns.actor]
      TenantsFixtures.create_default_chart(tenant.id)
      [account] = Ledger.get_account_by_slot!("expense", opts)

      vendor =
        Ledger.create_canonical_vendor!(
          %{
            tenant_id: tenant.id,
            name: "Order vendor",
            source_id: Ecto.UUID.generate(),
            source_system: "manual"
          },
          opts
        )

      today = Date.utc_today() |> Date.to_iso8601()

      header = %{
        "vendor_id" => vendor.id,
        "issued_at" => today,
        "expected_date" => today,
        "currency" => "USD",
        "document_number" => "PO-EDIT"
      }

      line = %{
        "description" => "Replacement parts",
        "quantity" => "2",
        "rate" => "25",
        "account_id" => account.id,
        "dimensions" => %{"project" => "Depot"}
      }

      {:ok, new, _} = live(conn, ~p"/purchase-orders/new")

      new
      |> form("#po-form")
      |> render_submit(%{"po" => header, "lines" => %{"0" => line}, "save_action" => "save"})

      {path, _} = assert_redirect(new)
      id = Path.basename(path)
      {:ok, original} = Document.get_latest_document_version(id, opts)

      {:ok, edit, _} = live(conn, path <> "/edit")

      edit
      |> form("#po-form")
      |> render_change(%{
        "po" => header,
        "lines" => %{"0" => Map.put(line, "quantity", "3")},
        "_target" => ["lines", "0", "quantity"]
      })

      edit |> form("#po-form") |> render_submit(%{"save_action" => "save"})
      assert_redirect(edit, path)
      {:ok, updated} = Document.get_latest_document_version(id, opts)
      assert updated.parent_version_id == original.id
      assert [edited_line] = updated.payload["lines"]
      assert Decimal.equal?(edited_line["amount"], "75")
      assert edited_line["dimensions"]["account_id"] == account.id

      {:ok, detail, _} = live(conn, path)
      detail |> element("button[phx-click=approve_po_direct]", "Approve") |> render_click()
      bill_path = ~p"/vendor-bills/new?from_po=#{id}"
      assert has_element?(detail, ~s(a[href="#{bill_path}"]), "Convert to Bill")

      if unquote(source) == :version_payload do
        {:ok, source_version} = Document.get_latest_document_version(id, opts)

        Repo.with_tenant(tenant.id, fn ->
          {1, _} =
            Repo.delete_all(
              where(DocumentLine, tenant_id: ^tenant.id, version_id: ^source_version.id)
            )
        end)
      end

      {:ok, bill_form, _} = live(conn, bill_path)

      assert has_element?(
               bill_form,
               ~s(input[name="lines[0][description]"][value="Replacement parts"])
             )

      bill_form |> form("#bill-form") |> render_submit(%{"save_action" => "save"})
      bill_id = bill_form |> assert_patch() |> URI.parse() |> Map.fetch!(:path) |> Path.basename()
      {:ok, billed} = Document.get_latest_document_version(bill_id, opts)
      assert [bill_line] = billed.payload["lines"]
      assert Decimal.equal?(bill_line["amount"], "75")
      assert bill_line["account_id"] == account.id
      assert bill_line["dimensions"]["project"] == "Depot"

      assert [%{document_id: ^bill_id}] =
               DocumentGraph.get_related(id, :fulfills, tenant.id, direction: :outgoing)

      [payable] = Ledger.get_account_by_slot!("ap", opts)

      DocumentPosting.assert_post_and_reverse(billed, {account.id, payable.id, "75"}, opts, fn ->
        bill_form |> element("#void-vendor-bill") |> render_click()
      end)

      {:ok, fulfilled, _} = live(conn, path)
      refute has_element?(fulfilled, "a", "Convert to Bill")
    end
  end
end
