# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.DocumentEditorOptionsTest do
  use BackfillWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Backfill.Domains.{Finance, Ledger}

  setup [:register_and_log_in_user]

  for path <- ~w(/vendor-bills /quotes /purchase-orders /sales-receipts /refund-receipts) do
    test "#{path} reads the item catalog when the editor opens and refreshes it on the next visit",
         %{conn: conn} do
      path = unquote(path)
      handler = {__MODULE__, make_ref()}
      :telemetry.attach(handler, [:backfill, :repo, :query], &__MODULE__.track_catalog/4, self())
      on_exit(fn -> :telemetry.detach(handler) end)

      {:ok, view, _html} = live(conn, path)
      pid = view.pid
      refute_received {:catalog_read, ^pid}

      render_patch(view, path <> "/new")
      assert_received {:catalog_read, ^pid}
      render_patch(view, path)
      refute_received {:catalog_read, ^pid}
      render_patch(view, path <> "/new")
      assert_received {:catalog_read, ^pid}
    end
  end

  test "returning to an open credit memo picks up another tab's item and preserves the draft", %{
    conn: conn,
    tenant: tenant
  } do
    {:ok, view, _} = live(conn, "/credit-memos/new")
    opts = [tenant: tenant.id, actor: conn.assigns.actor]

    account =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: Ecto.UUID.generate(),
          name: "Revenue",
          type: "income",
          active: true
        },
        opts
      )

    item =
      Finance.create_canonical_item!(
        %{
          tenant_id: tenant.id,
          canonical: %{
            "source_system" => "manual",
            "source_id" => Ecto.UUID.generate(),
            "name" => "New service",
            "item_type" => "service",
            "is_sold" => true,
            "is_purchased" => false,
            "revenue_account_id" => account.id
          }
        },
        opts
      )

    render_change(view, "validate", %{"credit_memo" => %{"document_number" => "MY-DRAFT"}})
    selector = ~s(option[data-id="#{item.id}"])
    refute has_element?(view, selector)
    assert has_element?(view, ~s(form[phx-window-focus="refresh_editor_options"]))
    render_focus(view, "refresh_editor_options")
    assert has_element?(view, selector)
    assert has_element?(view, ~s(input[name="credit_memo[document_number]"][value="MY-DRAFT"]))
  end

  def track_catalog(_, _, %{source: "finance_items"}, receiver),
    do: send(receiver, {:catalog_read, self()})

  def track_catalog(_, _, _, _), do: :ok
end
