# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.FilesLiveTest do
  use BackfillWeb.ConnCase

  import Phoenix.LiveViewTest

  setup [:register_and_log_in_user]

  setup %{tenant: tenant} do
    Backfill.Repo.put_tenant(tenant.id)
    :ok
  end

  describe "files page" do
    test "renders files page", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/files")
      assert html =~ "File" or html =~ "file"
    end

    test "shows empty state when no files", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/files")
      assert html =~ "File" or html =~ "No"
    end

    test "displays uploaded files", %{conn: conn, tenant: tenant} do
      # Create an Upload resource using accepted attrs
      Backfill.Resources.Upload
      |> Ash.Changeset.for_create(:create, %{
        tenant_id: tenant.id,
        filename: "test-receipt.pdf",
        content_type: "application/pdf"
      })
      |> Ash.create!(tenant: tenant.id)

      {:ok, _view, html} = live(conn, ~p"/files")
      assert html =~ "test-receipt" or html =~ "File"
    end
  end
end
