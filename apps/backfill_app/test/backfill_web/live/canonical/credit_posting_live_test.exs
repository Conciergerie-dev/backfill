# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.CreditPostingLiveTest do
  use BackfillWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Backfill.Domains.{Document, Finance, Ledger}
  alias Backfill.TenantsFixtures
  alias BackfillWeb.Test.DocumentPosting

  @moduletag sandbox_isolation: "REPEATABLE READ"

  setup [:register_and_log_in_user]

  for {kind, path, party_field, date_field, account_slot, debit_slot, credit_slot} <- [
        {"credit_memo", "/credit-memos", "customer_id", "issued_at", "revenue", "revenue", "ar"},
        {"vendor_credit", "/vendor-credits", "vendor_id", "credit_date", "expense", "ap",
         "expense"}
      ] do
    test "#{kind} saved in the editor posts and voids on the same account UUIDs", %{
      tenant: tenant,
      conn: conn
    } do
      TenantsFixtures.create_default_chart(tenant.id)
      opts = [tenant: tenant.id, actor: conn.assigns.actor]
      party = create_party(unquote(party_field), tenant.id, opts)
      [account] = Ledger.get_account_by_slot!(unquote(account_slot), opts)
      [debit] = Ledger.get_account_by_slot!(unquote(debit_slot), opts)
      [credit] = Ledger.get_account_by_slot!(unquote(credit_slot), opts)

      {:ok, editor, html} = live(conn, unquote(path) <> "/new")

      [line_key] =
        html
        |> LazyHTML.from_fragment()
        |> LazyHTML.query(~s(input[name="lines[0][id]"]))
        |> LazyHTML.attribute("value")

      editor
      |> form("form[phx-submit=save]")
      |> render_submit(%{
        unquote(kind) => %{
          unquote(party_field) => party.id,
          unquote(date_field) => Date.to_iso8601(Date.utc_today()),
          "currency" => "USD"
        },
        "lines" => %{
          "0" => %{
            "id" => line_key,
            "line_ref" => line_key,
            "account_id" => account.id,
            "description" => "Returned goods",
            "quantity" => "2",
            "rate" => "50"
          }
        },
        "save_action" => "save"
      })

      {detail_path, _flash} = assert_redirect(editor)
      assert String.starts_with?(detail_path, unquote(path) <> "/")
      id = Path.basename(detail_path)
      {:ok, view, _html} = live(conn, detail_path)

      {:ok, posted} = Document.get_latest_document_version(id, opts)
      assert [%{"line_key" => ^line_key}] = posted.payload["lines"]
      {:ok, edit, _html} = live(conn, detail_path <> "/edit")
      assert has_element?(edit, ~s(input[name="lines[0][id]"][value="#{line_key}"]))

      DocumentPosting.assert_post_and_reverse(posted, {debit.id, credit.id, "100"}, opts, fn ->
        view |> element("button[phx-click=void_#{unquote(kind)}]") |> render_click()
      end)
    end
  end

  defp create_party("customer_id", tenant_id, opts) do
    Finance.create_canonical_customer!(
      %{
        tenant_id: tenant_id,
        canonical: %{
          "source_id" => Ecto.UUID.generate(),
          "source_system" => "manual",
          "name" => "Returns customer"
        }
      },
      opts
    )
  end

  defp create_party("vendor_id", tenant_id, opts) do
    Ledger.create_canonical_vendor!(
      %{
        tenant_id: tenant_id,
        source_id: Ecto.UUID.generate(),
        source_system: "manual",
        name: "Returns vendor"
      },
      opts
    )
  end
end
