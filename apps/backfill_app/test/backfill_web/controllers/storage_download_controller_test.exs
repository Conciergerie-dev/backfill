# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.StorageDownloadControllerTest do
  use BackfillWeb.ConnCase, async: false

  alias Backfill.Domains.Import
  alias Backfill.Storage
  alias Backfill.TokenSalts
  alias BackfillWeb.StorageDownloadController

  setup do
    previous_config =
      for key <- [:storage_backend, :local_storage_path],
          do: {key, Application.get_env(:backfill_core, key)}

    storage_path =
      Path.join(System.tmp_dir!(), "backfill-downloads-#{System.unique_integer([:positive])}")

    Application.put_env(:backfill_core, :storage_backend, :local)
    Application.put_env(:backfill_core, :local_storage_path, storage_path)

    on_exit(fn ->
      Enum.each(previous_config, fn
        {key, nil} -> Application.delete_env(:backfill_core, key)
        {key, value} -> Application.put_env(:backfill_core, key, value)
      end)

      File.rm_rf!(storage_path)
    end)

    :ok
  end

  describe "upload_preview_url/2" do
    test "requires an authorized actor and an existing upload" do
      {user, tenant, membership} = Backfill.AccountsFixtures.user_with_tenant_fixture()
      actor = Backfill.Actor.new(user, tenant, membership)

      upload =
        Import.create_upload!(%{tenant_id: tenant.id, filename: "report.pdf"},
          actor: actor,
          tenant: tenant.id
        )

      url = StorageDownloadController.upload_preview_url(upload.id, actor)
      [_, token] = String.split(url, "token=")

      assert {:ok, data} =
               Phoenix.Token.verify(BackfillWeb.Endpoint, token_salt(), token, max_age: 3600)

      assert data.upload_id == upload.id
      assert data.tenant_id == tenant.id
      assert is_nil(StorageDownloadController.upload_preview_url(upload.id, tenant.id))
      assert is_nil(StorageDownloadController.upload_preview_url(Ecto.UUID.generate(), actor))
    end
  end

  describe "preview_headers_for_content_type/1" do
    test "serves normal preview-safe content types inline" do
      assert StorageDownloadController.preview_headers_for_content_type("application/pdf") ==
               {"application/pdf", "inline"}
    end

    test "does not serve SVG uploads inline" do
      assert StorageDownloadController.preview_headers_for_content_type("image/svg+xml") ==
               {"application/octet-stream", "attachment"}
    end
  end

  describe "attachment_download_url/4" do
    test "generates URL with token" do
      url =
        StorageDownloadController.attachment_download_url(
          attachment_key("tenant-123"),
          "tenant-123"
        )

      assert url =~ "/downloads/attachments?token="
    end

    test "generates verifiable token with tenant-bound key" do
      key = attachment_key("tenant-123")
      url = StorageDownloadController.attachment_download_url(key, "tenant-123")
      [_, token] = String.split(url, "token=")

      {:ok, data} =
        Phoenix.Token.verify(BackfillWeb.Endpoint, token_salt(), token, max_age: 3600)

      assert data.key == key
      assert data.tenant_id == "tenant-123"
    end

    test "includes filename and content_type when provided" do
      key = attachment_key("tenant-123")

      url =
        StorageDownloadController.attachment_download_url(
          key,
          "tenant-123",
          "invoice.pdf",
          "application/pdf"
        )

      [_, token] = String.split(url, "token=")

      {:ok, data} =
        Phoenix.Token.verify(BackfillWeb.Endpoint, token_salt(), token, max_age: 3600)

      assert data.key == key
      assert data.tenant_id == "tenant-123"
      assert data.filename == "invoice.pdf"
      assert data.content_type == "application/pdf"
    end

    test "refuses another tenant's stored attachment and preserves same-tenant downloads", %{
      conn: conn
    } do
      tenant_a = Backfill.TenantsFixtures.tenant_fixture().id
      tenant_b = Backfill.TenantsFixtures.tenant_fixture().id
      document_id = Ecto.UUID.generate()

      assert {:ok, %{key: own_key}} =
               Storage.put_attachment(tenant_a, document_id, "own.pdf", "own receipt")

      assert {:ok, %{key: foreign_key}} =
               Storage.put_attachment(tenant_b, document_id, "foreign.pdf", "foreign receipt")

      assert is_nil(StorageDownloadController.attachment_download_url(foreign_key, tenant_a))
      assert is_nil(StorageDownloadController.attachment_download_url(own_key, nil))

      url = StorageDownloadController.attachment_download_url(own_key, tenant_a, "own.pdf")
      assert response(get(conn, url), 200) == "own receipt"
      assert {:ok, "foreign receipt"} = Storage.get_attachment(foreign_key)
    end

    test "refuses traversal and malformed keys even with a matching tenant prefix" do
      for key <- [
            "attachments/tenant-123/../tenant-456/file.pdf",
            "attachments/tenant-123/expense/../file.pdf",
            "attachments/tenant-123//file.pdf",
            "attachments/tenant-123/expense/file.pdf/extra",
            "attachments/tenant-123/expense/file\\name.pdf",
            "attachments/tenant-123/expense/file" <> <<0>> <> ".pdf"
          ] do
        assert is_nil(StorageDownloadController.attachment_download_url(key, "tenant-123"))
      end
    end

    test "returns nil for keys without tenant prefix" do
      assert is_nil(
               StorageDownloadController.attachment_download_url(
                 "storage/key/file.pdf",
                 "tenant-123"
               )
             )
    end
  end

  describe "GET /downloads/attachments" do
    test "returns 422 when token is missing", %{conn: conn} do
      conn = get(conn, "/downloads/attachments")
      assert response(conn, 422) =~ "Missing token"
    end

    test "returns 403 for invalid token", %{conn: conn} do
      conn = get(conn, "/downloads/attachments?token=invalid")
      assert response(conn, 403) =~ "Invalid download link"
    end

    test "returns 403 for expired token", %{conn: conn} do
      # Sign a token with max_age of 0 by using a very old timestamp
      # We'll use a real token but verify it fails
      token =
        Phoenix.Token.sign(BackfillWeb.Endpoint, token_salt(), %{key: "test"}, signed_at: 0)

      conn = get(conn, "/downloads/attachments?token=#{token}")
      assert response(conn, 403) =~ "expired"
    end

    test "returns 403 for tenant-mismatched attachment token", %{conn: conn} do
      token =
        Phoenix.Token.sign(BackfillWeb.Endpoint, token_salt(), %{
          key: attachment_key("tenant-a"),
          tenant_id: "tenant-b"
        })

      conn = get(conn, "/downloads/attachments?token=#{token}")
      assert response(conn, 403) =~ "Invalid download link"
    end
  end

  describe "GET /downloads/uploads" do
    test "company deletion immediately revokes upload and attachment URLs while cleanup is pending" do
      tenant = Backfill.TenantsFixtures.tenant_fixture()

      upload =
        Import.create_upload!(%{tenant_id: tenant.id, filename: "private.pdf"},
          tenant: tenant.id,
          authorize?: false
        )

      {:ok, key} = Storage.put_upload(tenant.id, upload.id, upload.filename, "private bytes")

      Import.mark_upload_uploaded!(upload, %{storage_path: key},
        tenant: tenant.id,
        authorize?: false
      )

      {:ok, %{key: attachment_key}} =
        Storage.put_attachment(tenant.id, Ecto.UUID.generate(), "receipt.pdf", "receipt")

      upload_url = StorageDownloadController.upload_preview_url(upload.id, actor_for(tenant))

      attachment_url =
        StorageDownloadController.attachment_download_url(attachment_key, tenant.id)

      assert response(get(build_conn(), upload_url), 200) == "private bytes"
      assert response(get(build_conn(), attachment_url), 200) == "receipt"
      assert {:ok, _} = Backfill.Tenants.delete_tenant(tenant)
      assert response(get(build_conn(), upload_url), 404) == "File not found"
      assert response(get(build_conn(), attachment_url), 404) == "File not found"
      assert {:ok, "private bytes"} = Storage.get_upload(key)
    end

    test "soft-deleting an upload revokes its preview URL" do
      tenant = Backfill.TenantsFixtures.tenant_fixture()

      upload =
        Import.create_upload!(%{tenant_id: tenant.id, filename: "private.pdf"},
          tenant: tenant.id,
          authorize?: false
        )

      {:ok, key} = Storage.put_upload(tenant.id, upload.id, upload.filename, "private bytes")

      upload =
        Import.mark_upload_uploaded!(upload, %{storage_path: key},
          tenant: tenant.id,
          authorize?: false
        )

      url = StorageDownloadController.upload_preview_url(upload.id, actor_for(tenant))
      assert response(get(build_conn(), url), 200) == "private bytes"
      Import.soft_delete_upload!(upload, tenant: tenant.id, authorize?: false)
      assert response(get(build_conn(), url), 404) == "File not found"
    end

    test "returns 422 when token is missing", %{conn: conn} do
      conn = get(conn, "/downloads/uploads")
      assert response(conn, 422) =~ "Missing token"
    end

    test "returns 403 for invalid token", %{conn: conn} do
      conn = get(conn, "/downloads/uploads?token=invalid")
      assert response(conn, 403) =~ "Invalid download link"
    end
  end

  defp actor_for(tenant) do
    {user, _, membership} = Backfill.AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})
    Backfill.Actor.new(user, tenant, membership)
  end

  defp attachment_key(tenant_id), do: "attachments/#{tenant_id}/expense/file.pdf"
  defp token_salt, do: TokenSalts.salt!(:storage_download)
end
